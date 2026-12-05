#!/usr/bin/env python3
"""The reading half of check-aim-eligibility-egress.sh.

  --features enabled|disabled|disabled-control|control-drop <ChromiumLaunchArguments.swift>
      Print the feature list the shell passes, read from the source. "disabled-control" is
      the disabled list without the AI Mode features; "control-drop" is the AI Mode features in
      the off list, which the control launch takes out (engine_probe.py exec --drop-disabled).

  --expect darni|control [--scratch <dir>] [--lsof <file>] [--annotations <xml>] <net log>
      Read one launch's net log and print a summary without this Mac's paths. --annotations:
      the engine tree's tools/traffic_annotation/summary/annotations.xml, for the names.
      darni:   no request to /async/folae and none with the annotation aim_eligibility_fetch;
      control: that request was made and failed at the name lookup (ERR_NAME_NOT_RESOLVED).
      Both:    the log recorded other requests (so a missing one means something), every name
               lookup failed, and no socket connected to an address that is not loopback.
      Exit status 0 when all of that holds, 1 otherwise.
"""
import argparse
import ipaddress
import json
import os
import re
import sys

import importlib.util as _importlib_util

# The shell's feature lists, read once for every script (launch_features.py; loaded by path for python3 -I).
_spec = _importlib_util.spec_from_file_location("launch_features", os.path.join(os.path.dirname(os.path.abspath(__file__)), "launch_features.py"))
launch_features = _importlib_util.module_from_spec(_spec)
_spec.loader.exec_module(launch_features)

# Every AI Mode feature Darni turns off (security NA-01 added the server eligibility requests and the
# third-party entry point): the control launch turns none of them off, so it shows the request.
AIM_FEATURES = ["AimEnabled", "AimUrlNavigationFetchEnabled", "AimServerEligibilityEnabled",
                "AimServerRequestOnStartupEnabled", "AimServerRequestOnIdentityChangeEnabled", "Aim3pEntrypoint"]
AIM_PATH = "/async/folae"
AIM_ANNOTATION = "aim_eligibility_fetch"
# Names for the annotations a start is known to make; others print as their number.
KNOWN_ANNOTATIONS = [AIM_ANNOTATION, "network_time_component"]


def annotation_hash(name):
    """net/traffic_annotation/network_traffic_annotation.h, COMPUTE_NETWORK_TRAFFIC_ANNOTATION_ID_HASH."""
    value = 0
    for character in name.encode():
        value = (value * 31 + character) % 138003713
    return value


def print_features(kind, path):
    try:
        enabled, disabled = launch_features.shell_feature_lists(launch_features.load(path))
    except ValueError as error:
        sys.exit("check-aim-eligibility-egress: %s" % error)
    if kind == "enabled":
        names = enabled
    else:
        # The off list is its own names plus the engine's AI features (security NA-01).
        names = disabled
        if kind == "disabled-control":
            names = [name for name in names if name not in AIM_FEATURES]
        elif kind == "control-drop":
            names = [name for name in AIM_FEATURES if name in names]
    print(",".join(names))


def load_net_log(path):
    """A net log is one JSON object with one event per line. An engine that was killed leaves
    it without its end: keep every whole event line."""
    text = open(path, encoding="utf-8", errors="replace").read()
    try:
        return json.loads(text), text, False
    except json.JSONDecodeError:
        pass
    lines = text.rstrip().split("\n")
    while lines:
        candidate = "\n".join(lines).rstrip().rstrip(",") + "]}"
        try:
            return json.loads(candidate), text, True
        except json.JSONDecodeError:
            lines.pop()
    sys.exit("check-aim-eligibility-egress: FAIL: %s is not a net log" % path)


def is_loopback(address):
    host = address.rsplit(":", 1)[0].strip("[]") if (address.startswith("[") or address.count(":") == 1) else address
    try:
        return ipaddress.ip_address(host).is_loopback
    except ValueError:
        return False


def addresses_in(params):
    found = []
    for key in ("address", "remote_address", "peer_address"):
        value = params.get(key)
        if isinstance(value, str):
            found.append(value)
    value = params.get("address_list")
    if isinstance(value, list):
        found += [item for item in value if isinstance(item, str)]
    return found


def analyse(arguments):
    log, text, cut_short = load_net_log(arguments.net_log)
    constants = log.get("constants", {})
    type_names = {number: name for name, number in constants.get("logEventTypes", {}).items()}
    error_names = {number: name for name, number in constants.get("netError", {}).items()}
    annotation_names = {annotation_hash(name): name for name in KNOWN_ANNOTATIONS}
    if arguments.annotations:
        try:
            ids = re.findall(r'<item id="([^"]+)"', open(arguments.annotations, encoding="utf-8").read())
            annotation_names.update({annotation_hash(name): name for name in ids})
        except OSError:
            pass
    aim_hash = annotation_hash(AIM_ANNOTATION)

    def error_name(number):
        return "OK" if number == 0 else "%s (%d)" % (error_names.get(number, "?"), number)

    requests = {}   # source id -> {url, annotation, error}
    lookups = []    # {host, error, answered}
    open_lookup = {}  # source id -> the lookup that has not ended
    connects = {}   # address -> {event names, last error}
    connecting = {} # source id -> the address it last named
    for event in log.get("events", []):
        params = event.get("params") or {}
        source = (event.get("source") or {}).get("id")
        name = type_names.get(event.get("type"), str(event.get("type")))
        # REQUEST_ALIVE names the address and the annotation (a number in a string);
        # URL_REQUEST_START_JOB the address after redirects.
        if name in ("REQUEST_ALIVE", "URL_REQUEST_START_JOB") and "url" in params:
            entry = requests.setdefault(source, {"url": params["url"], "annotation": None, "error": None})
            if "traffic_annotation" in params:
                try:
                    entry["annotation"] = int(params["traffic_annotation"])
                except (TypeError, ValueError):
                    entry["annotation"] = params["traffic_annotation"]
            if AIM_PATH in params["url"]:
                entry["url"] = params["url"]
        if source in requests and "net_error" in params:
            requests[source]["error"] = params["net_error"]
        # Lookups share the resolver's source: a start names the host (after the rules:
        # "~notfound"), and the next result on that source is its end.
        if name == "HOST_RESOLVER_MANAGER_REQUEST":
            if "host" in params:
                lookups.append({"host": str(params["host"]), "error": None, "answered": False})
                open_lookup[source] = lookups[-1]
            elif source in open_lookup:
                entry = open_lookup.pop(source)
                entry["error"] = params.get("net_error", 0)
                entry["answered"] = "net_error" not in params or bool(params.get("results") or params.get("address_list"))
        # A connect names its address when it begins and its error when it ends, on the same source.
        for address in addresses_in(params):
            connects.setdefault(address, {"events": set(), "error": None})["events"].add(name)
            connecting[source] = address
        if "net_error" in params and "CONNECT" in name and source in connecting:
            connects[connecting[source]]["error"] = params["net_error"]

    def clean(value):
        if arguments.scratch:
            value = value.replace(arguments.scratch, "<scratch>")
        return re.sub(r"/(?:Users|private|var|tmp)/[^\s\"',]*", "<path>", value)

    command_line = clean(str(constants.get("clientInfo", {}).get("command_line", "")))
    # The command line is one string, its quotes gone: a switch ends where the next begins.
    switches = [switch.strip() for switch in re.findall(
        r"--(?:host-resolver-rules|enable-features|disable-features|headless)(?:=.*?)?(?= --|$)", command_line)]
    rules_kept = "--host-resolver-rules=MAP * ~NOTFOUND" in switches

    aim_requests = [r for r in requests.values() if AIM_PATH in r["url"] or r["annotation"] == aim_hash]
    raw_path_count = text.count(AIM_PATH)
    raw_annotation_count = len(re.findall(r'"traffic_annotation":\s*"?%d\b' % aim_hash, text))
    resolved = [l for l in lookups if l["answered"]]
    not_failed = [l for l in lookups if l["error"] is None]
    outside = {a: c for a, c in connects.items() if not is_loopback(a)}
    # The resolver's IPv6 probe is expected here, failed (no route). One that did not fail counts.
    outside_connected = {a: c for a, c in outside.items() if c["error"] in (None, 0)}

    print("--- %s ---" % arguments.expect)
    print("engine: %s" % constants.get("clientInfo", {}).get("version", "?"))
    for switch in switches:
        print("  " + switch)
    print("net log: %d events%s; %d URL requests, %d name lookups" % (
        len(log.get("events", [])), " (cut short: the engine was killed)" if cut_short else "", len(requests), len(lookups)))
    print("URL requests (annotation, result, address without its query):")
    for entry in requests.values():
        url = entry["url"] if AIM_PATH in entry["url"] else entry["url"].split("?")[0]
        annotation = annotation_names.get(entry["annotation"], entry["annotation"])
        print("  %-40s %-30s %s" % (annotation, "no result yet" if entry["error"] is None else error_name(entry["error"]), clean(url)[:140]))
    print("name lookups (name: result):")
    seen = {}
    for entry in lookups:
        key = (entry["host"], entry["error"], entry["answered"])
        seen[key] = seen.get(key, 0) + 1
    for (host, error, answered), count in seen.items():
        result = "ANSWERED" if answered else ("no result yet" if error is None else error_name(error))
        print("  %s: %s%s" % (host, result, " x%d" % count if count > 1 else ""))
    print("socket addresses that are not loopback (address: events, result):")
    if not outside:
        print("  none")
    for address, entry in outside.items():
        print("  %s: %s, %s" % (address, "/".join(sorted(entry["events"])), "no error recorded" if entry["error"] is None else error_name(entry["error"])))
    print("\"%s\" in the net log text: %d; \"traffic_annotation\":%d (%s): %d" % (
        AIM_PATH, raw_path_count, aim_hash, AIM_ANNOTATION, raw_annotation_count))
    if arguments.lsof:
        try:
            lines = [line.rstrip() for line in open(arguments.lsof, encoding="utf-8", errors="replace") if line.strip()]
        except OSError:
            lines = None
        print("lsof -i of the engine's processes, part-way through:")
        if lines is None:
            print("  not sampled")
        elif len(lines) <= 1:
            print("  no internet socket open")
        else:
            for line in lines[1:]:
                fields = line.split()
                print("  %s %s %s" % (fields[0], fields[-3] if len(fields) >= 3 else "", " ".join(fields[-2:])))

    failures = []
    if not rules_kept:
        failures.append("the engine's command line does not carry MAP * ~NOTFOUND")
    if not requests:
        failures.append("the net log holds no URL request at all, so it proves nothing")
    if resolved:
        failures.append("a name was resolved: " + ", ".join(sorted({l["host"] for l in resolved})))
    if outside_connected:
        failures.append("a socket connected outside this Mac: " + ", ".join(sorted(outside_connected)))
    if arguments.expect == "darni":
        if aim_requests or raw_path_count or raw_annotation_count:
            failures.append("the AI Mode eligibility request was made")
    else:
        if not aim_requests:
            failures.append("the control made no AI Mode eligibility request: the check cannot tell on from off")
        elif not all(r["annotation"] == aim_hash and AIM_PATH in r["url"] for r in aim_requests):
            failures.append("the control's request does not carry both the address and the annotation")
        elif not all(error_names.get(r["error"]) == "ERR_NAME_NOT_RESOLVED" for r in aim_requests):
            failures.append("the control's request did not fail at the name lookup")
    if not_failed:
        print("note: lookups still running at the end: "
              + ", ".join(sorted({l["host"] for l in not_failed})))
    if failures:
        for failure in failures:
            print("FAIL (%s): %s" % (arguments.expect, failure))
        return 1
    if arguments.expect == "darni":
        print("PASS (darni): no AI Mode eligibility request in %d URL requests; every lookup failed; nothing connected outside this Mac" % len(requests))
    else:
        print("PASS (control): the AI Mode eligibility request was made %d time(s) and failed with ERR_NAME_NOT_RESOLVED" % len(aim_requests))
    return 0


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--features", choices=["enabled", "disabled", "disabled-control", "control-drop"])
    parser.add_argument("--expect", choices=["darni", "control"])
    parser.add_argument("--scratch")
    parser.add_argument("--lsof")
    parser.add_argument("--annotations")
    parser.add_argument("path", metavar="file")
    arguments = parser.parse_args()
    if arguments.features:
        print_features(arguments.features, arguments.path)
        return 0
    if not arguments.expect:
        parser.error("--features or --expect is needed")
    arguments.net_log = arguments.path
    return analyse(arguments)


if __name__ == "__main__":
    sys.exit(main())
