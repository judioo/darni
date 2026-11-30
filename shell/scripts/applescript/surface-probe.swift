// Darni.sdef's real surface, off screen (security/PRE-agent-integration-applescript.md, ruling 7).
// check-surface.sh builds this into a UI-element app (no Dock tile, no window) whose Info.plist
// carries Darni.sdef, then runs it. The app sends Apple Events to itself: Cocoa scripting handles
// them exactly as it would another app's, and an event to one's own process needs no Automation
// consent, so no privacy prompt appears. The three commands are stubs here (the real ones are
// ScriptingController.swift's); what is checked is what Cocoa scripting lets through around them.
// Prints one line per event and exits 1 if anything outside the dictionary answered.
import AppKit

@objc(DarniListSpacesCommand) final class DarniListSpacesCommand: NSScriptCommand {
    override func performDefaultImplementation() -> Any? { [["id": "space-probe", "name": "Probe", "kind": "profile", "profile": "P"] as NSDictionary] as NSArray }
}
@objc(DarniFocusSpaceCommand) final class DarniFocusSpaceCommand: NSScriptCommand {
    override func performDefaultImplementation() -> Any? {
        scriptErrorNumber = 1002
        scriptErrorString = "stub: focus \(directParameter as? String ?? "")"
        return nil
    }
}
@objc(DarniOpenURLCommand) final class DarniOpenURLCommand: NSScriptCommand {
    override func performDefaultImplementation() -> Any? {
        scriptErrorNumber = 1003
        scriptErrorString = "stub: open \(directParameter as? String ?? "") in \(evaluatedArguments?["space"] as? String ?? "")"
        return nil
    }
}
extension NSApplication {
    @objc var darniScriptName: String { "Darni" }
    @objc var darniScriptVersion: String { "probe" }
}

func code(_ text: String) -> FourCharCode { text.utf8.reduce(0) { $0 << 8 | FourCharCode($1) } }
let null = NSAppleEventDescriptor.null()

/// An object specifier: `want` of `container`, by `form` (prop, indx).
func specifier(_ want: String, _ form: String, _ data: NSAppleEventDescriptor, in container: NSAppleEventDescriptor = null) -> NSAppleEventDescriptor {
    let record = NSAppleEventDescriptor.record().coerce(toDescriptorType: code("obj "))!
    record.setDescriptor(NSAppleEventDescriptor(typeCode: code(want)), forKeyword: code("want"))
    record.setDescriptor(NSAppleEventDescriptor(enumCode: code(form)), forKeyword: code("form"))
    record.setDescriptor(data, forKeyword: code("seld"))
    record.setDescriptor(container, forKeyword: code("from"))
    return record
}
func property(_ name: String, of container: NSAppleEventDescriptor = null) -> NSAppleEventDescriptor {
    specifier("prop", "prop", NSAppleEventDescriptor(typeCode: code(name)), in: container)
}
func index(_ cls: String, _ i: Int32, of container: NSAppleEventDescriptor = null) -> NSAppleEventDescriptor {
    specifier(cls, "indx", NSAppleEventDescriptor(int32: i), in: container)
}
func every(_ cls: String, of container: NSAppleEventDescriptor = null) -> NSAppleEventDescriptor {
    specifier(cls, "indx", NSAppleEventDescriptor(descriptorType: code("abso"), bytes: [UInt8]("all ".utf8), length: 4)!, in: container)
}

struct Probe {
    var name: String
    var eventClass: String
    var eventID: String
    var params: [(String, NSAppleEventDescriptor)] = []
    var mustAnswer: Bool
    /// For an answer: what it must hold (nil: anything).
    var answerHolds: ((NSAppleEventDescriptor) -> Bool)? = nil
}

func send(_ probe: Probe) -> (ok: Bool, text: String, result: NSAppleEventDescriptor?) {
    let event = NSAppleEventDescriptor(eventClass: code(probe.eventClass), eventID: code(probe.eventID),
                                       targetDescriptor: .currentProcess(), returnID: AEReturnID(kAutoGenerateReturnID),
                                       transactionID: AETransactionID(kAnyTransactionID))
    for (key, value) in probe.params { event.setParam(value, forKeyword: code(key)) }
    do {
        let reply = try event.sendEvent(options: [.waitForReply], timeout: 10)
        if let number = reply.paramDescriptor(forKeyword: code("errn")), number.int32Value != 0 {
            return (false, "error \(number.int32Value) \(reply.paramDescriptor(forKeyword: code("errs"))?.stringValue ?? "")", nil)
        }
        let result = reply.paramDescriptor(forKeyword: code("----"))
        return (true, "answered \(result?.stringValue ?? result.map { "\($0)" } ?? "nothing")", result)
    } catch {
        return (false, "error \((error as NSError).code)", nil)
    }
}

final class Delegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        DispatchQueue.main.async { self.run() }
    }

    func run() {
        let app = null
        let tab1 = index("CrTb", 1, of: index("cwin", 1))
        let probes: [Probe] = [
            // The dictionary's own surface: must answer.
            Probe(name: "get name", eventClass: "core", eventID: "getd", params: [("----", property("pnam"))], mustAnswer: true),
            Probe(name: "get version", eventClass: "core", eventID: "getd", params: [("----", property("vers"))], mustAnswer: true),
            Probe(name: "list spaces", eventClass: "Darn", eventID: "LsSp", mustAnswer: true),
            // Everything else: must fail.
            // Cocoa scripting builds `properties` from the class's own: exactly class, name and version.
            Probe(name: "get properties", eventClass: "core", eventID: "getd", params: [("----", property("pALL"))], mustAnswer: true,
                  answerHolds: { record in
                      let keys = (1...max(record.numberOfItems, 1)).compactMap { record.numberOfItems > 0 ? record.keywordForDescriptor(at: $0) : nil }
                      return Set(keys) == [code("pcls"), code("pnam"), code("vers")]
                  }),
            Probe(name: "get every window", eventClass: "core", eventID: "getd", params: [("----", every("cwin"))], mustAnswer: false),
            Probe(name: "get window 1", eventClass: "core", eventID: "getd", params: [("----", index("cwin", 1))], mustAnswer: false),
            Probe(name: "count windows", eventClass: "core", eventID: "cnte", params: [("----", app), ("kocl", NSAppleEventDescriptor(typeCode: code("cwin")))], mustAnswer: false),
            Probe(name: "count tabs", eventClass: "core", eventID: "cnte", params: [("----", app), ("kocl", NSAppleEventDescriptor(typeCode: code("CrTb")))], mustAnswer: false),
            Probe(name: "get URL of tab 1 of window 1", eventClass: "core", eventID: "getd", params: [("----", property("URL ", of: tab1))], mustAnswer: false),
            Probe(name: "make new tab", eventClass: "core", eventID: "crel", params: [("kocl", NSAppleEventDescriptor(typeCode: code("CrTb")))], mustAnswer: false),
            Probe(name: "make new window", eventClass: "core", eventID: "crel", params: [("kocl", NSAppleEventDescriptor(typeCode: code("cwin")))], mustAnswer: false),
            Probe(name: "set name", eventClass: "core", eventID: "setd", params: [("----", property("pnam")), ("data", NSAppleEventDescriptor(string: "x"))], mustAnswer: false),
            Probe(name: "get frontmost", eventClass: "core", eventID: "getd", params: [("----", property("pisf"))], mustAnswer: false),
            Probe(name: "get bookmarks bar", eventClass: "core", eventID: "getd", params: [("----", property("ChBB"))], mustAnswer: false),
            Probe(name: "get every bookmark folder", eventClass: "core", eventID: "getd", params: [("----", every("CrBF"))], mustAnswer: false),
            Probe(name: "get delegate (KVC)", eventClass: "core", eventID: "getd", params: [("----", property("dlgt"))], mustAnswer: false),
            Probe(name: "execute javascript", eventClass: "CrSu", eventID: "ExJa", params: [("----", tab1), ("JScr", NSAppleEventDescriptor(string: "1"))], mustAnswer: false),
            Probe(name: "reload", eventClass: "CrSu", eventID: "Rlod", params: [("----", tab1)], mustAnswer: false),
            Probe(name: "delete window 1", eventClass: "core", eventID: "delo", params: [("----", index("cwin", 1))], mustAnswer: false),
            Probe(name: "close window 1", eventClass: "core", eventID: "clos", params: [("----", index("cwin", 1))], mustAnswer: false),
            Probe(name: "save", eventClass: "core", eventID: "save", params: [("----", index("cwin", 1))], mustAnswer: false),
            Probe(name: "print", eventClass: "aevt", eventID: "pdoc", params: [("----", index("cwin", 1))], mustAnswer: false),
            Probe(name: "duplicate window 1", eventClass: "core", eventID: "clon", params: [("----", index("cwin", 1))], mustAnswer: false),
            Probe(name: "exists window 1", eventClass: "core", eventID: "doex", params: [("----", index("cwin", 1))], mustAnswer: false),
            Probe(name: "move window 1", eventClass: "core", eventID: "move", params: [("----", index("cwin", 1))], mustAnswer: false),
        ]
        var failures = 0
        for probe in probes {
            let (ok, text, result) = send(probe)
            let pass = ok == probe.mustAnswer && (!ok || probe.answerHolds.map { check in result.map(check) ?? false } ?? true)
            if !pass { failures += 1 }
            print("\(pass ? "PASS" : "FAIL") \(probe.name): \(text)")
        }
        // The stubs show the commands' parameters arrive (focus space "x", open url ... in space ...).
        print("INFO focus space: \(send(Probe(name: "", eventClass: "Darn", eventID: "FcSp", params: [("----", NSAppleEventDescriptor(string: "space-x"))], mustAnswer: false)).text)")
        print("INFO open url: \(send(Probe(name: "", eventClass: "Darn", eventID: "OpnU", params: [("----", NSAppleEventDescriptor(string: "https://a.test")), ("DspT", NSAppleEventDescriptor(string: "space-x"))], mustAnswer: false)).text)")
        print(failures == 0 ? "SURFACE PASS" : "SURFACE FAIL (\(failures))")
        fflush(stdout)
        exit(failures == 0 ? 0 : 1)
    }
}

let app = NSApplication.shared
app.setActivationPolicy(.prohibited)
let delegate = Delegate()
app.delegate = delegate
app.run()
