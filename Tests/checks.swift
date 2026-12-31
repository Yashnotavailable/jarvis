import AppKit
import Carbon.HIToolbox
var bad = 0
func t(_ ok: Bool, _ m: String) { if !ok { bad += 1; print("FAIL", m) } }
for s in ["Yes.","Yes, go ahead.","Yeah","Sure, do it","Go ahead","Yes please"] { t(Phrase.isYes(s), "yes: "+s) }
for s in ["No.","No, don't do that.","Don’t do it","yes no wait","Shall I quit Finder?","","I know","Please quit Finder again.","not sure","yesterday"] { t(!Phrase.isYes(s), "no: "+s) }
t(Phrase.afterName("Hey Jarvis, open Mail.") == "open Mail.", "after"); t(Phrase.afterName("What time is it, Jarvis?") == "What time is it", "before")
t(Phrase.afterName("Hey, Jarvis.") == "", "bare"); t(Phrase.afterName("I like bread") == nil, "none")
func q(_ s: String) -> String { Phrase.quick(s).map { $0.tool + ($0.args.values.first.map { " \($0)" } ?? "") } ?? "-" }
for (s,w) in [("What time is it?","clock"),("What's the time?","clock"),("What time is it in Tokyo?","-"),("Set the volume to 30%.","set_volume 30.0"),("Open Safari.","open_app Safari"),("Open Safari and play music","-"),("Open the garage","-"),("Pause the music","media pause"),("Next song","media next"),("Play some jazz","-"),("Open google.com","-")] { t(q(s)==w, "\(s) -> \(q(s)), wanted \(w)") }
t(Phrase.isStop("Jarvis, stop."), "stop"); t(!Phrase.isStop("stop the timer"), "stop timer")
for (s,w) in [("Click on Sign In.","click sign in"),("Click the search box","click search box"),("Scroll down.","scroll down"),("Press enter","press_key enter"),("Click the second link","-"),("Click it","-"),("Search for lofi music","-"),("Click save and close","-")] { t(q(s)==w, "\(s) -> \(q(s))") }
for l in ["Send","Delete message","Buy Now","Sign Out","Place Order","Turn Off","OK","Don’t Save"] { t(Risk.label(l), "risky \(l)") }
for l in ["Search","Images","Next","Sort by date","Downloads"] { t(!Risk.label(l), "safe \(l)") }
t(!Risk.isHarmless(["cmd","q"], inSearchBox:false),"cmd q"); t(!Risk.isHarmless(["return"], inSearchBox:false),"ret"); t(Risk.isHarmless(["return"], inSearchBox:true),"ret search"); t(Risk.isHarmless(["command","t"], inSearchBox:false),"cmd t"); t(!Risk.isHarmless(["command","shift","delete"], inSearchBox:false),"csd"); t(!Risk.isHarmless(["delete"], inSearchBox:false),"del"); t(!Risk.isHarmless(["space"], inSearchBox:false),"space")
MainActor.assumeIsolated {
 let app = NSApplication.shared; app.setActivationPolicy(.accessory)
 final class T: NSObject { var hits: [String] = []; @objc func go(_ b: NSButton) { hits.append(b.title) } }
 let h = T(), w = NSWindow(contentRect: .init(x:200,y:200,width:420,height:300), styleMask:[.titled,.closable], backing:.buffered, defer:false)
 w.title = "Jarvis practice window"; var y = 20.0
 for n in ["Save","Save As","Delete","Images"] { let b = NSButton(title:n,target:h,action:#selector(T.go)); b.frame = .init(x:20,y:y,width:120,height:28); y += 40; w.contentView!.addSubview(b) }
 let sf = NSSearchField(frame:.init(x:180,y:20,width:200,height:28)); sf.stringValue="private words"; w.contentView!.addSubview(sf)
 let pw = NSSecureTextField(frame:.init(x:180,y:60,width:200,height:28)); pw.stringValue="hunter2"; w.contentView!.addSubview(pw)
 w.orderFrontRegardless()
 var toggled = 0
 t(Hotkey.register("option+j") { toggled += 1 }, "hotkey registers"); t(!Hotkey.register("j") {}, "bare letter refused"); t(!Hotkey.register("option+nope") {}, "bad key refused")
 _ = Hotkey.register("f9") { toggled += 1 }
 var ev: EventRef?; CreateEvent(nil, OSType(kEventClassKeyboard), UInt32(kEventHotKeyPressed), 0, 0, &ev); SendEventToEventTarget(ev, GetApplicationEventTarget())
 DispatchQueue.main.asyncAfter(deadline:.now()+1.5) { MainActor.assumeIsolated {
  let all = Screen.collect(getpid())
  t(toggled >= 1, "hotkey fires"); t(!all.contains { $0.label.contains("private") || $0.label.contains("hunter") }, "field contents stay private")
  t(Screen.matches("save", in: all).map(\.label) == ["Save"], "exact beats prefix"); t(Screen.matches("the images button", in: all).map(\.label) == ["Images"], "filler words"); t(Screen.matches("banana", in: all).isEmpty, "missing")
  if let b = Screen.matches("images", in: all).first { t(AXUIElementPerformAction(b.element, kAXPressAction as CFString) == .success, "press ok") } else { t(false,"no images") }
  DispatchQueue.main.asyncAfter(deadline:.now()+0.5) { t(h.hits == ["Images"], "button really clicked \(h.hits)"); print(bad == 0 ? "ok   logic, safety rules and screen control" : "FAIL \(bad) checks"); exit(bad == 0 ? 0 : 1) }
 } }
 app.run()
}
