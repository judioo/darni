"""The verify copy: a Darni made only to be checked, under com.rearc.browser.verify
(security/PRE-verify-bundle-identifier.md).

- verify-bundle.sh: only the app's identifier changes, only on a bundle in release verification
  mode, and making a copy leaves the source as it was, byte for byte. cleanup unregisters the
  copy from LaunchServices and removes the verify defaults domain and folders, never the
  product's.
- sign-release.sh, run for real on a fake bundle with a fake codesign: a verify copy is signed
  with exactly what ships minus the entitlements tied to the App ID, without a profile,
  whatever the iCloud settings ask; a bundle with the product's identifier is signed as before.
- check-verify-bundle.py refuses anything that is not that.
- The exceptions list: the copies that keep com.rearc.browser (what ships, the upgrade and
  update steps, onscreen-check), and the scripts that refuse a verify copy for them.

Nothing is signed, no keychain or defaults domain is touched and no app starts (keychain_fakes.py)."""
import hashlib
import os
from pathlib import Path
import plistlib
import shutil
import subprocess
import sys
import tempfile
import unittest

sys.path.insert(0, str(Path(__file__).resolve().parent))
import window_fakes  # noqa: E402
from keychain_fakes import RELEASE, TEAM, VERIFICATION, FakeSigning, profile_grants  # noqa: E402

SCRIPTS = Path(__file__).resolve().parents[2]
RELEASE_DIR = SCRIPTS / "release"
VERIFY_BUNDLE = RELEASE_DIR / "verify-bundle.sh"
CHECK = RELEASE_DIR / "check-verify-bundle.py"
PRODUCT = "com.rearc.browser"
VERIFY = "com.rearc.browser.verify"
CONTAINER = "iCloud.com.rearc.browser"
FRAMEWORK = "Contents/Frameworks/Chromium Framework.framework"
HELPERS = {
    "Chromium Helper.app": "com.rearc.browser.helper",
    "Chromium Helper (Renderer).app": "com.rearc.browser.helper.renderer",
    "Chromium Helper (GPU).app": "com.rearc.browser.helper",
    "Chromium Helper (Alerts).app": "com.rearc.browser.framework.AlertNotificationService",
}
# The entitlements tied to the App ID: what a verify copy must not carry (condition 1).
APP_ID_KEYS = {"com.apple.application-identifier", "com.apple.developer.team-identifier",
               "com.apple.developer.icloud-container-identifiers", "com.apple.developer.icloud-services",
               "com.apple.developer.icloud-container-environment", "keychain-access-groups"}
QUIET = '#!/bin/bash\nprintf \'%s:%s\\n\' "$(basename "$0")" "$*" >> "$TEST_LOG"\n'


def tree_digest(root):
    """Every file's path, mode and bytes, and every link's target, under root."""
    digest = hashlib.sha256()
    for path in sorted(Path(root).rglob("*")):
        relative = str(path.relative_to(root)).encode()
        if path.is_symlink():
            digest.update(b"L" + relative + b"\0" + os.readlink(path).encode() + b"\0")
        elif path.is_file():
            digest.update(b"F" + relative + b"\0" + oct(path.stat().st_mode).encode() + b"\0" + path.read_bytes() + b"\0")
        else:
            digest.update(b"D" + relative + b"\0")
    return digest.hexdigest()


class Case(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory(prefix="rearc-verify-bundle-test-")
        self.addCleanup(temp.cleanup)
        self.root = Path(temp.name).resolve()
        self.fakes = FakeSigning(self.root)
        self.home = self.root / "home"
        (self.home / "Library").mkdir(parents=True)
        for name in ("lsregister", "defaults"):
            (self.fakes.bin / name).write_text(QUIET)
            (self.fakes.bin / name).chmod(0o755)
        # A copy of the signing scripts, as test_webauthn_group_signing.py makes: the copy has
        # no shell/signing.local.env beside it, so no test ever reads the real signing settings.
        self.scripts = self.root / "shell/scripts"
        (self.scripts / "release").mkdir(parents=True)
        for name in ("sign-release.sh", "icloud-signing.sh"):
            shutil.copy(SCRIPTS / name, self.scripts / name)
        for name in ("signing-env.sh", "check-keychain-groups.py", "shipped-keychain-groups.txt", "check-verify-bundle.py",
                     "verify-bundle.sh", "defaults_guard.sh", "real-id-exceptions.txt"):
            shutil.copy(RELEASE_DIR / name, self.scripts / "release" / name)
        shutil.copytree(RELEASE_DIR / "entitlements", self.scripts / "release/entitlements")

    def env(self, **extra):
        # The engine's code-sign clones are in a made-up folder too: no test removes one of this Mac's.
        return self.fakes.env(**{"HOME": str(self.home), "REARC_LSREGISTER": str(self.fakes.bin / "lsregister"),
                                 "REARC_CODE_SIGN_CLONE_DIR": str(self.root / "X"), **extra})

    def calls(self):
        return self.fakes.log.read_text().splitlines()

    def bundle(self, name, keys=RELEASE + VERIFICATION, bundle_id=PRODUCT, helpers=None, framework_id="com.rearc.browser.framework"):
        """A whole fake bundle: the app, the engine framework and its helpers, each with its own identifier."""
        app = self.fakes.app(name, keys=keys, bundle_id=bundle_id)
        framework = app / FRAMEWORK
        version = framework / "Versions/1.0"
        (version / "Helpers").mkdir(parents=True)
        (version / "Resources").mkdir()
        (version / "Chromium Framework").write_text("framework\n")
        (version / "Resources/Info.plist").write_bytes(plistlib.dumps({"CFBundleIdentifier": framework_id}))
        (framework / "Versions/Current").symlink_to("1.0")
        for helper, identifier in (HELPERS if helpers is None else helpers).items():
            (version / "Helpers" / helper / "Contents/MacOS").mkdir(parents=True)
            (version / "Helpers" / helper / "Contents/MacOS" / helper[:-4]).write_text("helper\n")
            (version / "Helpers" / helper / "Contents/Info.plist").write_bytes(plistlib.dumps({"CFBundleIdentifier": identifier}))
        (version / "Helpers/web_app_shortcut_copier").write_text("copier\n")
        return app

    def info(self, app):
        return plistlib.loads((Path(app) / "Contents/Info.plist").read_bytes())

    def tool(self, *arguments, **env):
        return subprocess.run(["bash", str(VERIFY_BUNDLE), *map(str, arguments)], capture_output=True, text=True,
                              env=self.env(**env), timeout=60)

    def profile_file(self):
        path = self.root / "release.provisionprofile"
        path.write_bytes(plistlib.dumps({"Entitlements": profile_grants(), "Name": "test"}))
        return path

    def sign(self, app, container=CONTAINER, **env):
        settings = dict(REARC_RELEASE_IDENTITY=f"Developer ID Application: Test ({TEAM})", REARC_TEAM_ID=TEAM)
        if container:
            settings.update(REARC_ICLOUD_CONTAINER=container, REARC_RELEASE_PROVISIONING_PROFILE=str(self.profile_file()))
        settings.update(env)
        self.assertFalse((self.scripts.parent / "signing.local.env").exists())
        return subprocess.run(["bash", str(self.scripts / "sign-release.sh"), str(app)], capture_output=True, text=True,
                              env=self.env(**settings), timeout=120)

    def check(self, app, *arguments):
        return subprocess.run([sys.executable, "-I", str(CHECK), str(app), *map(str, arguments)], capture_output=True, text=True,
                              env=self.env(), timeout=60)


class StampTests(Case):
    def test_the_identifier_is_the_one_the_shell_knows(self):
        self.assertEqual(self.tool("id").stdout.strip(), VERIFY)
        swift = (SCRIPTS.parent / "Sources/SidebarModel/BundleIdentity.swift").read_text()
        self.assertIn(f'public static let verifyIdentifier = "{VERIFY}"', swift)
        self.assertIn(f'public static let productIdentifier = "{PRODUCT}"', swift)
        # The three files that spell it themselves, so that each runs without the others: the
        # tool, the signing script (copied alone into a release tree) and the read-back check.
        allowed = {"release/verify-bundle.sh", "sign-release.sh", "release/check-verify-bundle.py",
                   # The defaults guard (security QD-06) spells its own allowlist; its table,
                   # tests/fixtures/defaults-domains.tsv, holds its two halves to the same answers.
                   "release/defaults_guard.py", "release/defaults_guard.sh"}
        for script in ("sign-release.sh", "release/verify-bundle.sh"):
            self.assertIn(f'VERIFY_ID="{VERIFY}"\n', (SCRIPTS / script).read_text(), script)
        self.assertIn(f'VERIFY_ID = "{VERIFY}"\n', CHECK.read_text())
        # No other script under shell/scripts names it in a line of code (consistency, should 1):
        # a script asks `verify-bundle.sh is-verify APP`, or reads `verify-bundle.sh id`. A new
        # check by hand fails here. Comments may name it; the tests are not looked at.
        named = set()
        for path in sorted(SCRIPTS.rglob("*")):
            if not path.is_file() or "tests" in path.parts or "__pycache__" in path.parts or path.suffix not in ("", ".sh", ".py", ".zsh", ".bash", ".txt"):
                continue
            try:
                lines = path.read_text().splitlines()
            except UnicodeDecodeError:
                continue
            if any(VERIFY in line and not line.lstrip().startswith("#") for line in lines):
                named.add(str(path.relative_to(SCRIPTS)))
        self.assertEqual(named, allowed)
        # The cleanup's own second spelling is deliberate, and says so.
        tool = (SCRIPTS / "release/verify-bundle.sh").read_text()
        self.assertIn(f'[[ $domain == {VERIFY} && $domain != "$PRODUCT_ID" ]]', tool)
        self.assertIn("spelled a second time here on purpose", tool)
        # The product's identifier in the Python tools that watch the person's own Darni (should 2).
        self.assertIn(f'OWNER_ID = "{PRODUCT}"\n', (SCRIPTS / "engine_probe.py").read_text())
        self.assertIn(f'PERSONS_BUNDLE_ID = "{PRODUCT}"\n', (SCRIPTS / "release/owner-data-watch.py").read_text())
        for watch, line in (("SelfTestDefaultsWatch.swift", "static let personDomain = BundleIdentity.ownerDefaultsDomain"),
                            ("SelfTestOwnerDataWatch.swift", "static let personsBundleIdentifier = BundleIdentity.productIdentifier")):
            self.assertIn(line, (SCRIPTS.parent / "Sources/ReArc/Engine" / watch).read_text(), watch)

    def test_stamp_changes_only_the_apps_identifier(self):
        app = self.bundle("a")
        before = self.info(app)
        nested = tree_digest(app / "Contents/Frameworks")
        result = self.tool("stamp", app)
        self.assertEqual(result.returncode, 0, result.stderr)
        after = self.info(app)
        self.assertEqual(after["CFBundleIdentifier"], VERIFY)
        self.assertEqual({k: v for k, v in after.items() if k != "CFBundleIdentifier"},
                         {k: v for k, v in before.items() if k != "CFBundleIdentifier"}, "no other key moved")
        self.assertEqual(tree_digest(app / "Contents/Frameworks"), nested, "the framework and helpers keep their identifiers")
        self.assertEqual(self.tool("is-verify", app).returncode, 0)

    def test_stamp_removes_the_profile_and_the_icloud_container(self):
        app = self.bundle("a")
        self.fakes.profile(app, profile_grants())
        subprocess.run(["plutil", "-insert", "ReArcICloudContainer", "-string", CONTAINER, str(app / "Contents/Info.plist")], check=True)
        self.assertEqual(self.tool("stamp", app).returncode, 0)
        self.assertFalse((app / "Contents/embedded.provisionprofile").exists(), "the profile is the App ID's")
        self.assertNotIn("ReArcICloudContainer", self.info(app))

    def test_a_bundle_that_may_ship_is_never_stamped(self):
        for label, keys in (("shipped", RELEASE), ("development", "")):
            with self.subTest(label):
                app = self.bundle(label, keys=keys)
                before = tree_digest(app)
                result = self.tool("stamp", app)
                self.assertEqual(result.returncode, 1)
                self.assertIn("not in release verification mode", result.stderr)
                self.assertEqual(tree_digest(app), before)
                self.assertEqual(self.tool("is-verify", app).returncode, 1)

    def test_another_apps_bundle_is_refused(self):
        app = self.bundle("other", bundle_id="com.example.other")
        result = self.tool("stamp", app)
        self.assertEqual(result.returncode, 1)
        self.assertIn("not a Darni bundle", result.stderr)

    def test_a_copy_leaves_its_source_byte_for_byte(self):
        # "The real-ID bundles are unchanged": the bundle that ships is the source of the copy.
        src = self.bundle("release")
        self.fakes.profile(src, profile_grants())
        before = tree_digest(src)
        result = self.tool("copy", src, self.root / "dist/verify")
        self.assertEqual(result.returncode, 0, result.stderr)
        copy = Path(result.stdout.strip())
        self.assertEqual(copy, self.root / "dist/verify/Darni.app")
        self.assertEqual(tree_digest(src), before, "making a verify copy changed the bundle it was made from")
        self.assertEqual(self.info(src)["CFBundleIdentifier"], PRODUCT)
        self.assertTrue((src / "Contents/embedded.provisionprofile").exists())
        self.assertEqual(self.info(copy)["CFBundleIdentifier"], VERIFY)
        self.assertFalse((copy / "Contents/embedded.provisionprofile").exists())
        self.assertEqual(tree_digest(copy / "Contents/Frameworks"), tree_digest(src / "Contents/Frameworks"))

    def test_a_copy_never_replaces_its_source(self):
        src = self.bundle("release")
        result = self.tool("copy", src, src.parent)
        self.assertEqual(result.returncode, 1)
        self.assertEqual(self.info(src)["CFBundleIdentifier"], PRODUCT)


class CleanupTests(Case):
    FOLDERS = ("Caches/{}", "Saved Application State/{}.savedState", "HTTPStorages/{}", "WebKit/{}", "Application Support/{}")

    def seed(self, domain):
        library = self.home / "Library"
        made = []
        for pattern in self.FOLDERS:
            folder = library / pattern.format(domain)
            folder.mkdir(parents=True)
            (folder / "file").write_text("x")
            made.append(folder)
        (library / "Preferences").mkdir(exist_ok=True)
        for file in (library / f"Preferences/{domain}.plist", library / f"HTTPStorages/{domain}.binarycookies"):
            file.write_text("x")
            made.append(file)
        return made

    def test_cleanup_unregisters_the_copy_by_path_and_removes_the_verify_domain(self):
        app = self.bundle("a", bundle_id=VERIFY)
        own, person = self.seed(VERIFY), self.seed(PRODUCT)
        # The person's data folder is "Application Support/ReArc", not named by an identifier.
        profile = self.home / "Library/Application Support/ReArc/Chromium/Default/Cookies"
        profile.parent.mkdir(parents=True)
        profile.write_text("x")
        person.append(profile)
        result = self.tool("cleanup", app)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn(f"lsregister:-u {app}", self.calls(), "unregistered by its path, not by its identifier")
        self.assertIn(f"defaults:delete {VERIFY}", self.calls())
        self.assertEqual([path for path in own if path.exists()], [], "the verify copy's folders are removed")
        self.assertEqual([path for path in person if not path.exists()], [], "the person's are never touched")
        self.assertEqual([line for line in self.calls() if line.startswith("defaults:") and line != f"defaults:delete {VERIFY}"], [])

    def clone(self, name, folder="X"):
        """A folder of code-sign clones as the engine leaves one: <name>/code_sign_clone.<suffix>/<a file>."""
        clone = self.root / folder / name
        (clone / "code_sign_clone.tKdILk").mkdir(parents=True)
        (clone / "code_sign_clone.tKdILk" / "ReArc").write_text("x")
        return clone

    def test_cleanup_removes_the_verify_copys_code_sign_clones_by_their_exact_name(self):
        # security/RULING-verify-bundle-id-160-port.md, condition 3: the engine names the folder
        # by the app's identifier. The exact name, never a match by its beginning.
        own = self.clone(f"{VERIFY}.code_sign_clone")
        kept = [self.clone(name) for name in [
            f"{PRODUCT}.code_sign_clone", "com.rearc.browser.preview.code_sign_clone", f"{VERIFY}2.code_sign_clone",
            f"{VERIFY}.code_sign_clone.old", f"{VERIFY}.helper.code_sign_clone", f"x.{VERIFY}.code_sign_clone", "com.google.Chrome.code_sign_clone"]]
        result = self.tool("cleanup", self.bundle("a", bundle_id=VERIFY))
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertFalse(own.exists())
        self.assertEqual([path.name for path in kept if not (path / "code_sign_clone.tKdILk" / "ReArc").exists()], [])
        self.assertIn("code-sign clones", result.stdout)
        # After the copy is gone, too.
        own = self.clone(f"{VERIFY}.code_sign_clone")
        self.assertEqual(self.tool("cleanup", self.root / "gone/Darni.app").returncode, 0)
        self.assertFalse(own.exists())
        self.assertTrue(all(path.exists() for path in kept))

    def test_cleanup_removes_a_link_in_place_of_the_clones_and_does_not_follow_it(self):
        persons = self.clone(f"{PRODUCT}.code_sign_clone")
        link = self.root / "X" / f"{VERIFY}.code_sign_clone"
        link.symlink_to(persons, target_is_directory=True)
        self.assertEqual(self.tool("cleanup", self.bundle("a", bundle_id=VERIFY)).returncode, 0)
        self.assertFalse(link.is_symlink())
        self.assertTrue((persons / "code_sign_clone.tKdILk" / "ReArc").exists(), "what the link named is untouched")

    def test_cleanup_leaves_the_clones_alone_for_any_other_bundle_and_without_their_folder(self):
        own = self.clone(f"{VERIFY}.code_sign_clone")
        for bundle_id in (PRODUCT, "com.rearc.browser.preview"):
            self.assertEqual(self.tool("cleanup", self.bundle(f"b-{bundle_id}", bundle_id=bundle_id)).returncode, 0)
            self.assertTrue(own.exists(), bundle_id)
        # No folder of clones at all (a Mac where no engine ever ran): nothing to remove, no failure.
        result = subprocess.run([str(VERIFY_BUNDLE), "cleanup", str(self.bundle("c", bundle_id=VERIFY))], capture_output=True, text=True,
                                env=self.env(REARC_CODE_SIGN_CLONE_DIR=str(self.root / "no-such-folder")), timeout=60)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertTrue(own.exists())

    def test_cleanup_never_touches_the_previews_identifier(self):
        # Darni Preview is a long-lived app with an identifier of its own, com.rearc.browser.preview
        # (2026-12-01): what it keeps is not a verify copy's, and no cleanup removes it.
        preview = "com.rearc.browser.preview"
        app = self.bundle("a", bundle_id=VERIFY)
        own, kept = self.seed(VERIFY), self.seed(preview)
        data = self.home / "Library/Application Support/ReArc Preview/sidebar.json"
        data.parent.mkdir(parents=True)
        data.write_text("{}")
        self.assertEqual(self.tool("cleanup", app).returncode, 0)
        self.assertEqual([path for path in own if path.exists()], [])
        self.assertEqual([path for path in kept + [data] if not path.exists()], [], "the preview's files are never removed")
        self.assertEqual([line for line in self.calls() if preview in line], [], "nothing names the preview's domain")
        # A preview bundle given to cleanup is no verify copy: nothing happens at all.
        self.fakes.log.write_text("")
        result = self.tool("cleanup", self.bundle("p", bundle_id=preview))
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual([line for line in self.calls() if line.startswith(("lsregister:", "defaults:"))], [])
        self.assertTrue(all(path.exists() for path in kept))
        # And it can never be stamped or signed as one.
        self.assertEqual(self.tool("is-verify", self.root / "p/Darni.app").returncode, 1)

    def test_cleanup_does_nothing_for_the_products_identifier(self):
        app = self.bundle("a")
        own, person = self.seed(VERIFY), self.seed(PRODUCT)
        result = self.tool("cleanup", app)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual([line for line in self.calls() if line.startswith(("lsregister:", "defaults:"))], [])
        self.assertTrue(all(path.exists() for path in own + person))

    def test_cleanup_does_nothing_for_a_folder_that_is_no_bundle(self):
        # A stub app without an Info.plist (other scripts' tests have them) is no verify copy.
        stub = self.root / "stub/Darni.app"
        (stub / "Contents/MacOS").mkdir(parents=True)
        own = self.seed(VERIFY)
        result = self.tool("cleanup", stub)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual([line for line in self.calls() if line.startswith(("lsregister:", "defaults:"))], [])
        self.assertTrue(all(path.exists() for path in own))

    def test_cleanup_after_the_copy_is_gone_still_removes_the_domain(self):
        self.seed(VERIFY)
        person = self.seed(PRODUCT)
        result = self.tool("cleanup", self.root / "gone/Darni.app")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn(f"defaults:delete {VERIFY}", self.calls())
        self.assertFalse((self.home / "Library/Caches" / VERIFY).exists())
        self.assertTrue(all(path.exists() for path in person))

    def test_the_launch_check_cleans_up_after_a_verify_copy_and_not_after_another(self):
        fake_open = (Path(__file__).parent / "test_check_launch.py").read_text().split('FAKE_OPEN = r"""', 1)[1].split('"""', 1)[0]
        stub = (Path(__file__).parent / "test_check_launch.py").read_text().split('STUB_APP = r"""', 1)[1].split('"""', 1)[0]
        (self.fakes.bin / "open").write_text(fake_open)
        (self.fakes.bin / "open").chmod(0o755)
        reports = self.root / "reports"
        reports.mkdir()
        # A first look at the windows is in the environment, as release.sh has taken one: the check
        # does not run itself under the watch, and no test reads this Mac's real window list.
        look = window_fakes.first_look(self.root / "prompt-look.json")
        # A copy with the product's identifier runs only for a step on the exceptions list
        # (qa-start-guard.sh, rule 3).
        for bundle_id, expected, named in ((VERIFY, True, ""), (PRODUCT, False, "onscreen-check")):
            with self.subTest(bundle_id):
                self.fakes.log.write_text("")
                app = self.bundle(f"launch-{expected}", bundle_id=bundle_id)
                (app / "Contents/MacOS/ReArc").write_text(stub)
                result = subprocess.run(["bash", str(SCRIPTS / "check-launch.sh"), str(app)], capture_output=True, text=True, timeout=120,
                                        env=self.env(REARC_CRASH_REPORTS=str(reports), REARC_TEST_REPORTS=str(reports),
                                                     REARC_CRASHPAD_DIRS=str(self.root / "crashpad"), DARNI_PROMPT_WATCH=look,
                                                     DARNI_REAL_ID_FOR=named))
                self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
                self.assertEqual(f"lsregister:-u {app}" in self.calls(), expected)
                self.assertEqual(f"defaults:delete {VERIFY}" in self.calls(), expected)
                self.assertEqual("a verify copy" in result.stdout, expected)


class SigningTests(Case):
    """sign-release.sh as committed, on fake bundles."""

    def test_a_verify_copy_is_signed_with_what_ships_minus_the_app_ids_entitlements(self):
        # What ships: the product's identifier, the profile, iCloud and the passkey group.
        shipped = self.bundle("shipped", keys=RELEASE)
        result = self.sign(shipped)
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        shipped_set = self.fakes.signed_entitlements(shipped)
        self.assertEqual({key for key in shipped_set if key in APP_ID_KEYS}, APP_ID_KEYS, "the fixture ships every App ID entitlement")

        # The verify copy, signed with the very same settings.
        verification = self.bundle("verifying")
        self.assertEqual(self.sign(verification).returncode, 0)
        copy = Path(self.tool("copy", verification, self.root / "dist/verify").stdout.strip())
        result = self.sign(copy)
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        verify_set = self.fakes.signed_entitlements(copy)

        self.assertEqual(verify_set, {key: value for key, value in shipped_set.items() if key not in APP_ID_KEYS},
                         "exactly what ships minus the App ID's entitlements")
        self.assertEqual(verify_set, plistlib.loads((RELEASE_DIR / "entitlements/app.entitlements").read_bytes()))
        self.assertEqual(set(verify_set), {"com.apple.security.device.audio-input", "com.apple.security.device.bluetooth",
                                           "com.apple.security.device.camera", "com.apple.security.device.print",
                                           "com.apple.security.device.usb", "com.apple.security.personal-information.location",
                                           "com.apple.security.personal-information.photos-library"})
        self.assertFalse((copy / "Contents/embedded.provisionprofile").exists(), "no profile, whatever the settings name")
        self.assertNotIn("ReArcICloudContainer", self.info(copy))
        self.assertIn("check-verify-bundle: PASS", result.stdout)
        self.assertNotIn("iCloud: container", result.stdout)
        # Against the bundle as it ships, by the checker itself.
        compared = self.check(copy, "--shipped", shipped)
        self.assertEqual(compared.returncode, 0, compared.stdout + compared.stderr)
        self.assertIn("minus", compared.stdout)

    def test_a_verify_copy_is_signed_under_its_identifier_and_its_helpers_under_theirs(self):
        app = self.bundle("a")
        self.assertEqual(self.tool("stamp", app).returncode, 0)
        result = self.sign(app)
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        signs = [line for line in self.calls() if line.startswith("codesign:--force --sign")]
        outer = [line for line in signs if line.endswith(str(app))]
        self.assertEqual(len(outer), 1)
        self.assertIn(f"--identifier {VERIFY} ", outer[0])
        self.assertIn("--options restrict,library,runtime,kill", outer[0], "the hardened runtime stays")
        named = [line for line in signs if "--identifier" in line and line not in outer]
        self.assertEqual(len(named), 1, "only the shortcut copier is named besides the app")
        self.assertIn(f"--identifier {PRODUCT}.web_app_shortcut_copier ", named[0], "nested code keeps the product's name")
        self.assertNotIn(VERIFY, named[0].split(" /")[0])
        # The helpers get the entitlements they always get.
        helpers = app / FRAMEWORK / "Versions/1.0/Helpers"
        renderer = plistlib.loads((RELEASE_DIR / "entitlements/helper-renderer.entitlements").read_bytes())
        self.assertEqual(self.fakes.signed_entitlements(helpers / "Chromium Helper (Renderer).app"), renderer)
        self.assertEqual(self.fakes.signed_entitlements(helpers / "Chromium Helper.app"), {})

    def test_the_products_identifier_is_signed_as_before(self):
        # A verification bundle with the product's identifier (the upgrade steps' copies):
        # the profile and the iCloud entitlements, and no passkey group.
        app = self.bundle("real")
        result = self.sign(app)
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        signed = self.fakes.signed_entitlements(app)
        self.assertEqual(signed["com.apple.application-identifier"], f"{TEAM}.{PRODUCT}")
        self.assertEqual(signed["com.apple.developer.icloud-container-identifiers"], [CONTAINER])
        self.assertNotIn("keychain-access-groups", signed)
        self.assertTrue((app / "Contents/embedded.provisionprofile").exists())
        self.assertEqual(self.info(app)["CFBundleIdentifier"], PRODUCT)
        self.assertNotIn("check-verify-bundle", result.stdout)
        outer = [line for line in self.calls() if line.startswith("codesign:--force --sign") and line.endswith(str(app))]
        self.assertIn(f"--identifier {PRODUCT} ", outer[0])

    def test_a_verify_identifier_without_verification_mode_is_never_signed(self):
        app = self.bundle("shippable", keys=RELEASE, bundle_id=VERIFY)
        result = self.sign(app)
        self.assertEqual(result.returncode, 1, result.stdout)
        self.assertIn("without release verification mode", result.stderr)
        self.assertEqual([line for line in self.calls() if line.startswith("codesign:--force")], [])

    def test_an_unknown_identifier_is_never_signed(self):
        result = self.sign(self.bundle("other", bundle_id="com.rearc.browser.verify2"))
        self.assertEqual(result.returncode, 1)
        self.assertIn("neither com.rearc.browser nor com.rearc.browser.verify", result.stderr)

    def test_icloud_signing_refuses_a_verify_copy(self):
        script = f'''set -euo pipefail
die() {{ echo "die: $*" >&2; exit 1; }}
source "{self.scripts}/icloud-signing.sh"
SIGN_IDENTITY=test TEAM_ID={TEAM} REARC_ICLOUD_CONTAINER={CONTAINER}
icloud_prepare "{self.bundle("a", bundle_id=VERIFY)}" {VERIFY} "{self.profile_file()}" "{RELEASE_DIR}/entitlements/app.entitlements" "{self.root}/out.entitlements"
'''
        result = subprocess.run(["bash", "-c", script], capture_output=True, text=True, env=self.env())
        self.assertEqual(result.returncode, 1)
        self.assertIn("never signed for iCloud", result.stderr)
        self.assertFalse((self.root / "out.entitlements").exists())


class CheckTests(Case):
    """check-verify-bundle.py: each thing a verify copy must be."""

    def sound(self, name="sound"):
        app = self.bundle(name)
        self.assertEqual(self.tool("stamp", app).returncode, 0)
        self.assertEqual(self.sign(app).returncode, 0)
        return app

    def test_a_sound_verify_copy_passes(self):
        result = self.check(self.sound())
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertIn("no provisioning profile", result.stdout)
        self.assertEqual(self.tool("check", self.sound("again")).returncode, 0, "verify-bundle.sh check runs it")

    def test_the_products_identifier_fails(self):
        app = self.bundle("real")
        self.assertEqual(self.sign(app, container="").returncode, 0)
        result = self.check(app)
        self.assertEqual(result.returncode, 1)
        self.assertIn("CFBundleIdentifier is 'com.rearc.browser'", result.stderr)

    def test_one_entitlement_more_or_fewer_fails(self):
        base = plistlib.loads((RELEASE_DIR / "entitlements/app.entitlements").read_bytes())
        cases = {
            "the application identifier": ({**base, "com.apple.application-identifier": f"{TEAM}.{VERIFY}"}, "com.apple.application-identifier"),
            "a keychain access group": ({**base, "keychain-access-groups": [f"{TEAM}.{VERIFY}"]}, "keychain-access-groups"),
            "the iCloud container": ({**base, "com.apple.developer.icloud-container-identifiers": [CONTAINER]}, "icloud-container-identifiers"),
            "the team": ({**base, "com.apple.developer.team-identifier": TEAM}, "team-identifier"),
            "get-task-allow": ({**base, "com.apple.security.get-task-allow": True}, "get-task-allow"),
            "no camera": ({k: v for k, v in base.items() if k != "com.apple.security.device.camera"}, "lacks com.apple.security.device.camera"),
            "nothing at all": ({}, "lacks com.apple.security.device.usb"),
        }
        for label, (entitlements, message) in cases.items():
            with self.subTest(label):
                app = self.sound(label.replace(" ", "-"))
                self.fakes.sign(app, entitlements)
                result = self.check(app)
                self.assertEqual(result.returncode, 1, result.stdout)
                self.assertIn(message, result.stderr)

    def test_a_profile_a_container_or_no_verification_mode_fails(self):
        app = self.sound("profile")
        self.fakes.profile(app, profile_grants())
        self.assertIn("embedded provisioning profile", self.check(app).stderr)

        app = self.sound("container")
        subprocess.run(["plutil", "-insert", "ReArcICloudContainer", "-string", CONTAINER, str(app / "Contents/Info.plist")], check=True)
        self.assertIn("names an iCloud container", self.check(app).stderr)

        app = self.sound("no-mode")
        subprocess.run(["plutil", "-remove", "ReArcReleaseVerification", str(app / "Contents/Info.plist")], check=True)
        result = self.check(app)
        self.assertEqual(result.returncode, 1)
        self.assertIn("not in release verification mode", result.stderr)

    def test_a_helper_or_the_framework_under_the_verify_identifier_fails(self):
        # Condition 3: only the app's identifier changes.
        app = self.bundle("helpers", helpers={**HELPERS, "Chromium Helper.app": "com.rearc.browser.verify.helper"})
        self.assertEqual(self.tool("stamp", app).returncode, 0)
        self.sign(app)
        result = self.check(app)
        self.assertEqual(result.returncode, 1)
        self.assertIn("Chromium Helper.app has the identifier 'com.rearc.browser.verify.helper'", result.stderr)

        app = self.bundle("framework", framework_id="com.rearc.browser.verify.framework")
        self.assertEqual(self.tool("stamp", app).returncode, 0)
        self.sign(app)
        self.assertIn("the engine framework has the identifier", self.check(app).stderr)

    def test_a_signature_under_another_identifier_fails(self):
        app = self.sound("renamed")
        store = self.fakes.signed / os.path.realpath(app).strip("/").replace("/", "%")
        Path(str(store) + ".identifier").write_text(PRODUCT)
        result = self.check(app)
        self.assertEqual(result.returncode, 1)
        self.assertIn("signed under the identifier 'com.rearc.browser'", result.stderr)


class ExceptionsTests(Case):
    """The copies that keep com.rearc.browser, and what refuses a verify copy for them."""

    def test_the_list_names_what_keeps_the_products_identifier(self):
        names = self.tool("exceptions").stdout.split()
        self.assertEqual(names, ["shipped", "upgrade", "rename-update", "onscreen-check", "cloudkit-dev", "perf"])
        for name in names:
            self.assertEqual(self.tool("exception", name).returncode, 0, name)
        for name in ("selftest", "launch-check", "qa", "safe-browsing", "", "shipped x", "clip", "bench", "perf-check", "per"):
            self.assertEqual(self.tool("exception", name).returncode, 1, name)
        # One whole name: a word with a line break in it is several patterns to grep, and matched.
        for name in ("shipped\nupgrade", "shipped\nnothing", "nothing\nshipped", "shipped\n", "Shipped", ".*", "*"):
            self.assertEqual(self.tool("exception", name).returncode, 1, repr(name))

    def test_require_real_refuses_a_verify_copy_and_takes_the_product(self):
        self.assertEqual(self.tool("require-real", self.bundle("real"), "a step").returncode, 0)
        result = self.tool("require-real", self.bundle("copy", bundle_id=VERIFY), "a step")
        self.assertEqual(result.returncode, 1)
        self.assertIn("a step needs a copy with the product's identifier", result.stderr)
        self.assertIn("real-id-exceptions.txt", result.stderr)

    def test_what_ships_is_never_a_verify_copy(self):
        # The rename gate, as release.sh runs it on the shipped bundle (no --qa).
        from test_check_rename import CheckRenameTests
        gate = CheckRenameTests("test_the_bridge_bundle_passes")
        gate.setUp()
        self.addCleanup(gate.doCleanups)
        shipped = gate.run_gate(gate.app(info={"CFBundleIdentifier": VERIFY, "ReArcReleaseVerification": True}))
        self.assertEqual(shipped.returncode, 1)
        self.assertIn("CFBundleIdentifier is 'com.rearc.browser.verify', expected 'com.rearc.browser'", shipped.stderr)
        self.assertEqual(gate.run_gate(gate.app(name="b/Darni.app")).returncode, 0, "the product's identifier ships")

    def test_a_qa_bundle_may_be_a_verify_copy_only_in_verification_mode(self):
        from test_check_rename import CheckRenameTests
        gate = CheckRenameTests("test_the_bridge_bundle_passes")
        gate.setUp()
        self.addCleanup(gate.doCleanups)
        verify = gate.run_gate(gate.app(name="a/Darni.app", info={"CFBundleIdentifier": VERIFY, "ReArcReleaseVerification": True}), "--qa")
        self.assertEqual(verify.returncode, 0, verify.stderr)
        self.assertIn("verify copy's id com.rearc.browser.verify", verify.stderr)
        self.assertIn("id com.rearc.browser.verify,", verify.stdout)
        bare = gate.run_gate(gate.app(name="b/Darni.app", info={"CFBundleIdentifier": VERIFY}), "--qa")
        self.assertEqual(bare.returncode, 1)
        self.assertIn("without ReArcReleaseVerification", bare.stderr)
        # Its helpers must not follow it.
        moved = gate.run_gate(gate.app(name="c/Darni.app", info={"CFBundleIdentifier": VERIFY, "ReArcReleaseVerification": True},
                                       helpers={"Chromium Helper.app": "com.rearc.browser.verify.helper"}), "--qa")
        self.assertEqual(moved.returncode, 1)
        self.assertIn("expected one under com.rearc.browser", moved.stderr)
        self.assertEqual(gate.run_gate(gate.app(name="d/Darni.app"), "--qa").returncode, 0, "--real-id-for: the product's identifier")
        other = gate.run_gate(gate.app(name="e/Darni.app", info={"CFBundleIdentifier": "com.rearc.browser.verify2"}), "--qa")
        self.assertEqual(other.returncode, 1)

    def test_an_upgrade_step_refuses_a_verify_copy_as_the_new_build(self):
        bundles = RELEASE_DIR / "upgrade-bundles.sh"
        new = subprocess.run(["bash", str(bundles), "new", str(self.bundle("copy", bundle_id=VERIFY))], capture_output=True, text=True, env=self.env())
        self.assertEqual(new.returncode, 1)
        self.assertIn("an upgrade check needs a copy with the product's identifier", new.stderr)
        real = subprocess.run(["bash", str(bundles), "new", str(self.bundle("real"))], capture_output=True, text=True, env=self.env())
        self.assertEqual(real.returncode, 0, real.stderr)
        upgrade = subprocess.run(["bash", str(RELEASE_DIR / "check-upgrade.sh"), str(self.bundle("copy2", bundle_id=VERIFY)), "-", str(self.root)],
                                 capture_output=True, text=True, env=self.env(), timeout=60)
        self.assertEqual(upgrade.returncode, 1)
        self.assertIn("is a verify copy", upgrade.stderr)

    def test_the_copy_of_a_previous_release_keeps_the_products_identifier(self):
        previous = self.bundle("previous", keys=RELEASE)
        sign = self.root / "sign-stub.sh"
        sign.write_text("#!/bin/bash\nexit 0\n")
        sign.chmod(0o755)
        made = subprocess.run(["bash", str(RELEASE_DIR / "upgrade-bundles.sh"), "previous", str(previous), str(self.root / "work")],
                              capture_output=True, text=True, env=self.env(REARC_UPGRADE_SIGN=str(sign)))
        self.assertEqual(made.returncode, 0, made.stderr)
        copy = Path(made.stdout.strip())
        self.assertNotEqual(copy, previous)
        self.assertEqual(self.info(copy)["CFBundleIdentifier"], PRODUCT)
        self.assertIs(self.info(copy)["ReArcReleaseVerification"], True)

    def test_the_update_check_refuses_a_verify_copy(self):
        real, copy = self.bundle("from"), self.bundle("to", bundle_id=VERIFY)
        work = SCRIPTS.parent / "dist" / f"verify-bundle-test-{os.getpid()}"   # prepare refuses the agent's scratch space
        self.addCleanup(shutil.rmtree, work, True)
        result = subprocess.run(["bash", str(RELEASE_DIR / "check-rename-update.sh"), "prepare", "--from", str(real), "--to", str(copy),
                                 "--work", str(work)], capture_output=True, text=True, env=self.env(), timeout=60)
        self.assertEqual(result.returncode, 1)
        self.assertIn("the update check needs a copy with the product's identifier", result.stderr)
        self.assertEqual(self.info(copy)["CFBundleIdentifier"], VERIFY)
        self.assertEqual([path.name for path in work.iterdir()] if work.exists() else [], [], "nothing was made")

    def test_the_onscreen_check_refuses_a_verify_copy(self):
        data = self.root / "data"
        data.mkdir()
        script = SCRIPTS / "applescript/onscreen-check.sh"
        result = subprocess.run(["bash", str(script), "--app", str(self.bundle("qa", bundle_id=VERIFY)), "--data-dir", str(data)],
                                capture_output=True, text=True, env=self.env(), timeout=60, stdin=subprocess.DEVNULL)
        self.assertEqual(result.returncode, 2)
        self.assertIn("onscreen-check.sh needs a copy with the product's identifier", result.stderr)
        self.assertIn("--real-id-for onscreen-check", result.stderr)
        self.assertEqual([line for line in self.calls() if line.startswith("defaults:")], [], "no defaults domain was read or written")


if __name__ == "__main__":
    unittest.main()
