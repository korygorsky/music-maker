// Spike harnesses, run from the command line. Each one writes its results as JSON and quits:
//   Lumora --transcribe out.json a.aiff b.aiff   recognize spoken files (no mic, no sound)
//   Lumora --echo-test out.json                  how much music bleeds into the mic, with and without echo cancellation
//   Lumora --speech-test out.json                speak commands through the speakers while the music plays
//   Lumora --probe out.json                      what the page can use in the web view (silent)
@preconcurrency import AVFoundation
import AppKit
import CoreAudio
import Speech

@MainActor
enum Spikes {
    static func runIfAsked(_ options: LaunchOptions, shell: Shell) {
        // A test run may start while someone works in another app: macOS can leave the window behind theirs, and
        // WebKit won't start audio in a page nobody can see. So float it above the others, just for the test.
        if options.echoTest != nil || options.speechTest != nil || options.probe != nil || options.listenCheck != nil
            || options.voiceCheck != nil {
            Task {
                for _ in 0..<20 where shell.webView.window == nil { try? await Task.sleep(for: .milliseconds(50)) }
                // SwiftUI may not create the window when the app is launched in the background while someone is
                // using another app; then the page counts as hidden and WebKit won't start its audio.
                let window = shell.webView.window ?? {
                    windowSource = "made by the harness"
                    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1100, height: 760),
                                          styleMask: [.titled, .closable, .resizable, .miniaturizable], backing: .buffered, defer: false)
                    window.title = "Lumora (test)"
                    window.isReleasedWhenClosed = false
                    window.contentView = shell.webView
                    window.center()
                    return window
                }()
                window.level = .floating
                window.collectionBehavior.formUnion([.canJoinAllSpaces, .fullScreenAuxiliary])
                window.orderFrontRegardless()
                NSApp.activate()
                window.makeKey()
            }
        }
        if let out = options.transcribeOut {
            Task { await finish(out) { try await transcribe(options.transcribeFiles) } }
        } else if let out = options.echoTest {
            Task { await finish(out) { try await echoTest(shell, recordingsNextTo: out) } }
        } else if let out = options.speechTest {
            Task { await finish(out) { try await speechTest(shell) } }
        } else if let out = options.voiceCheck {
            Task { await finish(out) { try await voiceCheck(shell) } }
        } else if let out = options.listenCheck {
            Task { await finish(out) { try await listenCheck(shell) } }
        } else if let out = options.micCheck {
            Task { await finish(out) { try await micCheck() } }
        } else if let out = options.probe {
            Task { await finish(out) { try await probe(shell) } }
        }
    }

    nonisolated(unsafe) static var windowSource = "SwiftUI"

    private static func finish(_ out: URL, _ body: () async throws -> [String: Any]) async {
        var result: [String: Any]
        do { result = try await body() } catch { result = ["error": String(describing: error)] }
        let data = (try? JSONSerialization.data(withJSONObject: result, options: [.prettyPrinted, .sortedKeys])) ?? Data()
        try? data.write(to: out)
        NSApplication.shared.terminate(nil)
    }

    // MARK: Recognition of spoken files

    /// Each file is played into a session in real time, followed by silence as a mic would hear after someone
    /// stops talking, so the timing of the finished phrase is what a person would get.
    private static func transcribe(_ files: [URL]) async throws -> [String: Any] {
        var items: [[String: Any]] = []
        for file in files {
            let log = EventLog()
            let audio = FileAudio(url: file, trailingSilence: 4)
            audio.onSpeechEnd = { log.mark("speechEnd") }
            let session = SpeechSession(locale: Locale(identifier: "en-US"), audio: audio) { log.add($0) }
            let run = Task { await session.run() }
            try await Task.sleep(for: .seconds(audio.duration + 4.5))
            await session.stop()
            await run.value
            items.append(["file": file.lastPathComponent, "seconds": audio.duration] .merging(log.summary()) { a, _ in a })
        }
        return ["files": items]
    }

    // MARK: What the page can use

    private static func probe(_ shell: Shell) async throws -> [String: Any] {
        await shell.waitForLoad()
        if let error = shell.loadError { return ["loadError": error] }
        await shell.waitUntilVisible()
        // Each check gives up after 5 s, so a call the web view never answers shows as a timeout.
        let limit = "const within = (p) => Promise.race([p, new Promise((_, no) => setTimeout(() => no(new Error('timed out')), 5000))]);"
        let basics = try await shell.run("""
            return { url: location.href, secure: window.isSecureContext, mediaDevices: !!navigator.mediaDevices,
                     caches: typeof caches, speech: window.SpeechRecognition?.name ?? null, title: document.title,
                     visibility: document.visibilityState, focus: document.hasFocus() };
            """)
        let storage = try await shell.run(limit + """
            const out = {};
            const url = 'https://smpldsnds.github.io/drum-machines/LM-2/dm.json';
            try { out.sampleFetch = (await within(fetch(url))).status; } catch (e) { out.fetchError = String(e); }
            try {
              const cache = await within(caches.open('lumora-probe'));
              await within(cache.put(url, await within(fetch(url))));
              out.cacheStorage = !!(await within(cache.match(url)));
              await caches.delete('lumora-probe');
            } catch (e) { out.cacheError = String(e); }
            return out;
            """)
        let audio = try await shell.run(limit + """
            try {
              const ctx = new AudioContext();
              await within(ctx.resume());
              const out = { state: ctx.state, sampleRate: ctx.sampleRate, baseLatency: ctx.baseLatency, outputLatency: ctx.outputLatency };
              await ctx.close();
              return out;
            } catch (e) { return { audioError: String(e) }; }
            """)
        _ = try await shell.run("window.__clicks = 0; document.addEventListener('click', () => window.__clicks++, true)")
        try await shell.click("#pill") // harmless: shows the listening state
        try await Task.sleep(for: .milliseconds(300))
        let audioAfterClick = try await shell.run(limit + """
            try {
              const ctx = new AudioContext();
              await within(ctx.resume());
              const state = ctx.state;
              await ctx.close();
              return { state, activated: navigator.userActivation?.hasBeenActive ?? null };
            } catch (e) { return { audioError: String(e), activated: navigator.userActivation?.hasBeenActive ?? null }; }
            """)
        let clicks = try await shell.run("return window.__clicks")
        // Keeps playing while minimized? A quiet tone, so the clocks have something running.
        let backgroundStart = try await shell.run(limit + """
            try {
            window.__bg = new AudioContext();
            const osc = window.__bg.createOscillator(), gain = window.__bg.createGain();
            gain.gain.value = 0.0001;
            osc.connect(gain).connect(window.__bg.destination);
            osc.start();
            await within(window.__bg.resume());
            window.__ticks = 0;
            window.__timer = setInterval(() => window.__ticks++, 25);
            // Tone's clock ticks from a Worker (Tone/core/clock/Ticker.ts, "worker" source), every 50 ms by default.
            window.__workerTicks = 0;
            const blob = new Blob(["setInterval(() => postMessage(0), 50)"], { type: "text/javascript" });
            window.__worker = new Worker(URL.createObjectURL(blob));
            window.__worker.onmessage = () => window.__workerTicks++;
            window.__bgStart = { audio: window.__bg.currentTime, wall: performance.now() };
            return { visibility: document.visibilityState, state: window.__bg.state };
            } catch (e) { return { error: String(e), visibility: document.visibilityState }; }
            """)
        shell.webView.window?.miniaturize(nil)
        try await Task.sleep(for: .seconds(4))
        let background = try await shell.run("""
            if (!window.__bgStart) return null;
            const s = window.__bgStart, wall = (performance.now() - s.wall) / 1000;
            const out = { visibility: document.visibilityState, state: window.__bg.state, wallSeconds: Math.round(wall * 100) / 100,
                          audioSeconds: Math.round((window.__bg.currentTime - s.audio) * 100) / 100,
                          timerTicksPerSecond: Math.round(window.__ticks / wall),
                          workerTicksPerSecond: Math.round(window.__workerTicks / wall) };
            clearInterval(window.__timer);
            window.__worker.terminate();
            await window.__bg.close();
            return out;
            """)
        shell.webView.window?.deminiaturize(nil)
        let w = shell.webView.window
        let window: [String: Any] = [
            "exists": w != nil, "visible": w?.isVisible ?? false, "key": w?.isKeyWindow ?? false,
            "onActiveSpace": w?.isOnActiveSpace ?? false, "occlusionVisible": w?.occlusionState.contains(.visible) ?? false,
            "appActive": NSApplication.shared.isActive, "frame": w.map { NSStringFromRect($0.frame) } ?? "",
            "windows": NSApplication.shared.windows.map { "\(type(of: $0)) '\($0.title)' visible=\($0.isVisible)" },
        ]
        let page: Any? = ["window": window, "minimized": background ?? NSNull(), "beforeMinimizing": backgroundStart ?? NSNull(), "basics": basics ?? NSNull(), "storage": storage ?? NSNull(), "audio": audio ?? NSNull(), "clicks": clicks ?? NSNull(),
                          "audioAfterClick": audioAfterClick ?? NSNull()]
        return ["page": page ?? NSNull()]
    }

    /// The native mic alone, before the page opens its own: is it allowed, and does it hear the room?
    private static func micCheck() async throws -> [String: Any] {
        func step(_ s: String) { FileHandle.standardError.write(Data("[mic-check] \(s)\n".utf8)) }
        step("start")
        let before = AVCaptureDevice.authorizationStatus(for: .audio).rawValue
        let granted = await AVCaptureDevice.requestAccess(for: .audio)
        var out: [String: Any] = ["statusBefore": before, "granted": granted,
                                  "statusAfter": AVCaptureDevice.authorizationStatus(for: .audio).rawValue]
        step("granted \(granted)")
        out["appInputMuted"] = AVAudioApplication.shared.isInputMuted
        step("muted read")
        if granted {
            await Lumora.shell.waitForLoad()
            step("loaded")
            await Lumora.shell.waitUntilVisible()
            out["pageVisibility"] = try? await Lumora.shell.run("return document.visibilityState")
            let timed = "return await Promise.race([(async () => {\n" + measureInPage + "\n})(), new Promise((r) => setTimeout(() => r({ timedOut: true }), 12000))]);"
            do { out["page"] = try await Lumora.shell.run(timed, ["echoCancellation": false, "seconds": 3]) } catch { out["pageError"] = String(describing: error) }
            step("page done")
            out["raw"] = try encode(await MicMeter.measure(seconds: 3, voiceProcessing: false))
            step("raw done")
            do { out["vp"] = try encode(await MicMeter.measure(seconds: 3, warmup: 2, voiceProcessing: true)) } catch { out["vpError"] = String(describing: error) }
        }
        return out
    }

    /// The first run asks the person for the mic; the tests wait for their answer.
    private static func micAccess() async throws {
        guard await AVCaptureDevice.requestAccess(for: .audio) else { throw SpikeError.noMicrophone }
    }

    enum SpikeError: Error { case noMicrophone }

    // MARK: Echo cancellation

    private static let startMusic = """
        const form = document.querySelector('#say-form'), box = document.querySelector('#say');
        if (pushToTalk) window.dispatchEvent(new KeyboardEvent('keydown', { key: 'm' }));
        for (const text of requests) {
          box.value = text;
          form.requestSubmit();
          await new Promise((r) => setTimeout(r, 3000));
        }
        return document.querySelector('#stream')?.innerText.slice(-800) ?? '';
        """

    private static let musicRequests = [
        "disco chords D minor 7 two bars into F major 7 into G",
        "bring in a bass line",
        "disco drums",
        "sparkly arpeggiator on top",
    ]

    /// The web app's own mic, as getUserMedia gives it, with WebKit's echo cancellation on or off.
    private static let measureInPage = """
        const stream = await navigator.mediaDevices.getUserMedia({ audio: { echoCancellation, noiseSuppression: false, autoGainControl: false } });
        const ctx = new AudioContext();
        const analyser = ctx.createAnalyser();
        analyser.fftSize = 4096;
        ctx.createMediaStreamSource(stream).connect(analyser);
        const buf = new Float32Array(analyser.fftSize);
        const sleep = (ms) => new Promise((r) => setTimeout(r, ms));
        await sleep(1500);
        let sum = 0, n = 0, loud = 0;
        const end = performance.now() + seconds * 1000;
        while (performance.now() < end) {
          analyser.getFloatTimeDomainData(buf);
          let s = 0;
          for (const v of buf) s += v * v;
          const rms = Math.sqrt(s / buf.length);
          sum += rms * rms; n++;
          if (rms > 0.004) loud++;
          await sleep(85);
        }
        const settings = stream.getAudioTracks()[0].getSettings();
        stream.getTracks().forEach((t) => t.stop());
        await ctx.close();
        const rms = Math.sqrt(sum / n);
        return { rmsDBFS: Math.round(200 * Math.log10(rms)) / 10, overVoiceThreshold: Math.round(100 * loud / n) / 100,
                 echoCancellation: settings.echoCancellation ?? null, windows: n };
        """

    private static func echoTest(_ shell: Shell, recordingsNextTo out: URL) async throws -> [String: Any] {
        try await micAccess()
        await shell.waitForLoad()
        await shell.waitUntilVisible()
        let page = try await shell.run("return { secure: window.isSecureContext, caches: typeof caches, url: location.href }")
        let streamText = try await shell.run(startMusic, ["requests": musicRequests, "pushToTalk": true])
        try await Task.sleep(for: .seconds(8)) // samples arrive and the loop settles
        let bleed = out.deletingPathExtension().appendingPathExtension("music-bleed.caf")

        var result: [String: Any] = ["page": page ?? NSNull(), "stream": streamText ?? "", "devices": audioDevices(),
                                      "windowSource": windowSource, "pageVisibility": (try? await shell.run("return document.visibilityState")) ?? NSNull()]
        // Each phase on its own: one that fails (voice processing can refuse to start) doesn't lose the rest.
        func phase(_ name: String, _ body: () async throws -> Any?) async {
            do { result[name] = try await body() ?? NSNull() } catch { result[name] = ["error": String(describing: error)] }
        }
        await phase("web_music_raw") { try encode(await MicMeter.measure(seconds: 6, voiceProcessing: false, record: bleed)) }
        await phase("web_music_native_vp") { try encode(await MicMeter.measure(seconds: 6, warmup: 3, voiceProcessing: true)) }
        await phase("web_music_webkit_aec_on") { try await shell.run(measureInPage, ["echoCancellation": true, "seconds": 6]) }
        await phase("web_music_webkit_aec_off") { try await shell.run(measureInPage, ["echoCancellation": false, "seconds": 6]) }

        _ = try? await shell.run("document.querySelector('#pause').click()")
        try await Task.sleep(for: .seconds(1.5))
        await phase("silence_raw") { try encode(await MicMeter.measure(seconds: 4, voiceProcessing: false)) }
        // Control: the same music played by the native engine that does the echo cancellation.
        await phase("native_music_raw") { try encode(await MicMeter.measure(seconds: 6, voiceProcessing: false, play: bleed)) }
        await phase("native_music_native_vp") { try encode(await MicMeter.measure(seconds: 6, warmup: 3, voiceProcessing: true, play: bleed)) }
        return result
    }

    /// The default input and output devices, by name, from the audio hardware.
    private static func audioDevices() -> [String: String] {
        func name(_ selector: AudioObjectPropertySelector) -> String {
            var id = AudioDeviceID(0)
            var size = UInt32(MemoryLayout<AudioDeviceID>.size)
            var address = AudioObjectPropertyAddress(mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
            guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &id) == noErr else { return "?" }
            var cfName: Unmanaged<CFString>?
            size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
            address.mSelector = kAudioObjectPropertyName
            guard AudioObjectGetPropertyData(id, &address, 0, nil, &size, &cfName) == noErr, let cfName else { return "?" }
            return cfName.takeRetainedValue() as String
        }
        return ["input": name(kAudioHardwarePropertyDefaultInputDevice), "output": name(kAudioHardwarePropertyDefaultOutputDevice)]
    }

    private static func encode(_ level: MicLevel) throws -> Any {
        try JSONSerialization.jsonObject(with: JSONEncoder().encode(level))
    }

    // MARK: Speech while the music plays

    private static let phrases = [
        "bring in a tambourine",
        "make the bassline more live",
        "more reverb on the keys",
        "change the key to E minor",
        "D minor 7, two bars, into F major 7, into G",
        "make it an organ with a Leslie and a phaser",
        "128 BPM",
    ]

    private static func speechTest(_ shell: Shell) async throws -> [String: Any] {
        try await micAccess()
        await shell.waitForLoad()
        await shell.waitUntilVisible()
        let log = EventLog()
        let lifecycle = Lifecycle()
        shell.speech.observe = { id, event in
            log.add(event)
            lifecycle.add(id, event)
        }
        // Hands-free (the default): Start turns on listening; the typed requests start the music.
        _ = try await shell.run(startMusic, ["requests": musicRequests, "pushToTalk": false])
        try await Task.sleep(for: .seconds(8))

        var withMusic: [[String: Any]] = []
        for phrase in phrases { withMusic.append(try await speak(phrase, log: log)) }
        _ = try await shell.run("document.querySelector('#pause').click()")
        try await Task.sleep(for: .seconds(2))
        var quiet: [[String: Any]] = []
        for phrase in phrases { quiet.append(try await speak(phrase, log: log)) }

        let stream = try await shell.run("return document.querySelector('#stream')?.innerText.slice(-3000) ?? ''")
        return ["with_music": withMusic, "quiet": quiet, "app_stream_tail": stream ?? "", "sessions": lifecycle.entries,
                "devices": audioDevices(), "windowSource": windowSource,
                "pageVisibility": (try? await shell.run("return document.visibilityState")) ?? NSNull()]
    }

    /// Silent: the window shows each command, the person reads it aloud, and the native recognizer (through the
    /// page's SpeechRecognition, as speech.ts uses it) reports what it heard. Nothing is played.
    private static func voiceCheck(_ shell: Shell) async throws -> [String: Any] {
        try await micAccess()
        await shell.waitForLoad()
        await shell.waitUntilVisible()
        let log = EventLog()
        let lifecycle = Lifecycle()
        shell.speech.observe = { id, event in
            log.add(event)
            lifecycle.add(id, event)
        }
        let show = { (big: String, small: String) async in
            _ = try? await shell.run("""
                let o = document.getElementById('lumora-voice-check');
                if (!o) {
                  o = document.createElement('div'); o.id = 'lumora-voice-check';
                  o.style.cssText = 'position:fixed;inset:0;z-index:2147483647;background:#0b0b10;color:#f4f4f8;display:flex;flex-direction:column;align-items:center;justify-content:center;gap:28px;font:600 52px system-ui;text-align:center;padding:40px';
                  o.innerHTML = '<div id="vc-big"></div><div id="vc-small" style="font:400 24px system-ui;opacity:.65"></div>';
                  document.body.append(o);
                }
                o.querySelector('#vc-big').textContent = big;
                o.querySelector('#vc-small').textContent = small;
                """, ["big": big, "small": small])
        }
        await show("Get ready", "Read each command aloud when it appears, in your normal voice.")
        _ = try await shell.run("""
            const r = new window.SpeechRecognition();
            r.continuous = true; r.interimResults = true; r.lang = navigator.language || 'en-US';
            r.onend = () => { if (!window.__vcDone) setTimeout(() => { try { r.start(); } catch {} }, 150); };
            r.start(); window.__vcRec = r;
            """)
        try await Task.sleep(for: .seconds(4))

        var items: [[String: Any]] = []
        let lines = phrases + ["sparkly arpeggiator on top"]
        for (i, phrase) in lines.enumerated() {
            log.reset()
            await show("“\(phrase)”", "Read this now  ·  \(i + 1) of \(lines.count)")
            try await Task.sleep(for: .seconds(phrase.count > 30 ? 8 : 6))
            await show("…", "Next one coming")
            try await Task.sleep(for: .seconds(1.5))
            items.append(["said": phrase].merging(log.summary()) { a, _ in a })
        }
        await show("Done, thanks!", "Closing in a moment.")
        _ = try await shell.run("window.__vcDone = true; window.__vcRec?.stop();")
        try await Task.sleep(for: .seconds(2))
        return ["phrases": items, "sessions": lifecycle.entries, "devices": audioDevices(), "windowSource": windowSource,
                "lang": (try? await shell.run("return navigator.language")) ?? NSNull()]
    }

    /// Quick: Start (no music), then one spoken phrase. Shows whether the page's listening reaches the native side.
    private static func listenCheck(_ shell: Shell) async throws -> [String: Any] {
        try await micAccess()
        await shell.waitForLoad()
        await shell.waitUntilVisible()
        let log = EventLog()
        let lifecycle = Lifecycle()
        shell.speech.observe = { id, event in
            log.add(event)
            lifecycle.add(id, event)
        }
        _ = try await shell.run("""
            const proto = (window.AudioContext ?? window.webkitAudioContext).prototype;
            window.__ctxLog = [];
            const resume = proto.resume;
            proto.resume = function () { window.__ctxLog.push('resume from ' + this.state); window.__lastCtx = this;
              return resume.call(this).then((v) => { window.__ctxLog.push('resumed: ' + this.state); return v; }, (e) => { window.__ctxLog.push('resume failed ' + e); throw e; }); };
            """)
        try await shell.click("#start-button")
        try await Task.sleep(for: .seconds(4))
        let started = try await shell.run("""
            return { ctxLog: window.__ctxLog, ctxState: window.__lastCtx?.state ?? null, visibility: document.visibilityState, focus: document.hasFocus(),
                     sessionStarted: (document.querySelector('#stream')?.innerText ?? '').includes('session.start'),
                     streamTail: (document.querySelector('#stream')?.innerText ?? '').slice(-400) };
            """)
        let before = try await shell.run(pageListenState)
        let manual = try await shell.run("""
            const ev = [];
            const r = new window.SpeechRecognition();
            r.continuous = true; r.interimResults = true; r.lang = 'en-US';
            r.onstart = () => ev.push('start'); r.onerror = (e) => ev.push('error ' + e.error); r.onend = () => ev.push('end');
            r.onresult = (e) => ev.push('result ' + e.results[0][0].transcript);
            try { r.start(); ev.push('called'); } catch (e) { ev.push('threw ' + e.name + ': ' + e.message); }
            window.__probeRec = r; window.__probeEv = ev;
            await new Promise((res) => setTimeout(res, 3000));
            return ev.slice();
            """)
        let heard = try await speak("bring in a tambourine", log: log)
        let manualAfter = try await shell.run("window.__probeRec?.stop(); await new Promise((r) => setTimeout(r, 2000)); return window.__probeEv")
        let window = shell.webView.window
        let windowState: [String: Any] = ["source": windowSource, "exists": window != nil, "visible": window?.isVisible ?? false,
            "occlusionVisible": window?.occlusionState.contains(.visible) ?? false, "onActiveSpace": window?.isOnActiveSpace ?? false,
            "appActive": NSApp.isActive, "key": window?.isKeyWindow ?? false, "frame": window.map { NSStringFromRect($0.frame) } ?? "",
            "screen": window?.screen?.localizedName ?? "none"]
        return ["window": windowState, "started": started ?? NSNull(), "before": before ?? NSNull(), "manual": manual ?? NSNull(), "manualAfter": manualAfter ?? NSNull(), "heard": heard, "sessions": lifecycle.entries, "after": try await shell.run(pageListenState) ?? NSNull(),
                "devices": audioDevices()]
    }

    private static let pageListenState = """
        return { recognizer: window.SpeechRecognition?.name ?? null, bridge: !!window.webkit?.messageHandlers?.lumoraSpeech,
                 lang: navigator.language, startGone: document.querySelector('#start')?.classList.contains('gone') ?? null,
                 status: document.querySelector('#status')?.innerText ?? null, listen: document.querySelector('[data-listen], #listen, .listen')?.textContent ?? null };
        """

    /// Says a phrase through the speakers and returns what the recognizer finished with, and how fast.
    private static func speak(_ phrase: String, log: EventLog) async throws -> [String: Any] {
        log.reset()
        let say = Process()
        say.executableURL = URL(fileURLWithPath: "/usr/bin/say")
        say.arguments = ["-r", "185", phrase]
        try say.run()
        while say.isRunning { try await Task.sleep(for: .milliseconds(20)) }
        log.mark("speechEnd")
        try await Task.sleep(for: .seconds(4))
        return ["said": phrase].merging(log.summary()) { a, _ in a }
    }
}

/// Every session start, end and error, never reset.
final class Lifecycle: @unchecked Sendable {
    private let lock = NSLock()
    private var list: [String] = []
    private let start = ContinuousClock.now
    private var results = 0

    func add(_ id: Int, _ event: SpeechEvent) {
        lock.withLock {
            let t = String(format: "%.1f", Double((ContinuousClock.now - start).components.seconds))
            switch event {
            case .started: list.append("\(t)s #\(id) started")
            case .ended: list.append("\(t)s #\(id) ended after \(results) results")
            case let .error(code, message): list.append("\(t)s #\(id) error \(code): \(message)")
            case .result: results += 1
            }
        }
    }

    var entries: [String] { lock.withLock { list } }
}

/// What a session reported, with times relative to when the log began (or was reset).
final class EventLog: @unchecked Sendable {
    private let lock = NSLock()
    private var start = ContinuousClock.now
    private var finals: [(Double, String)] = []
    private var firstInterim: Double?
    private var lastInterim: (Double, String)?
    private var marks: [String: Double] = [:]
    private var errors: [String] = []

    private var now: Double {
        let d = ContinuousClock.now - start
        return (Double(d.components.seconds) + Double(d.components.attoseconds) / 1e18)
    }

    func reset() {
        lock.withLock {
            start = .now
            finals = []
            firstInterim = nil
            lastInterim = nil
            marks = [:]
            errors = []
        }
    }

    func mark(_ name: String) { lock.withLock { marks[name] = now } }

    func add(_ event: SpeechEvent) {
        lock.withLock {
            switch event {
            case let .result(text, isFinal):
                let trimmed = text.trimmingCharacters(in: .whitespaces)
                guard !trimmed.isEmpty else { return }
                if isFinal { finals.append((now, trimmed)) } else {
                    if firstInterim == nil { firstInterim = now }
                    lastInterim = (now, trimmed)
                }
            case let .error(code, message): errors.append("\(code): \(message)")
            default: break
            }
        }
    }

    func summary() -> [String: Any] {
        lock.withLock {
            let end = marks["speechEnd"]
            let round = { (x: Double) in (x * 100).rounded() / 100 }
            var out: [String: Any] = [
                "heard": finals.map(\.1).joined(separator: " "),
                "finals": finals.map { ["at": round($0.0), "text": $0.1] },
                "errors": errors,
            ]
            if let firstInterim { out["first_interim_at"] = round(firstInterim) }
            if let lastInterim {
                out["last_interim"] = lastInterim.1
                out["last_interim_at"] = round(lastInterim.0)
                // The last word change is about when the person stopped talking, so this approximates the wait.
                if let last = finals.last, last.0 >= lastInterim.0 { out["final_after_last_interim"] = round(last.0 - lastInterim.0) }
            }
            if let end {
                out["speech_end_at"] = round(end)
                if let last = finals.last { out["final_after_speech_end"] = round(last.0 - end) }
            }
            return out
        }
    }
}

/// An audio file played into the recognizer in real time, then silence, as a mic would hear it.
final class FileAudio: SpeechAudio, @unchecked Sendable {
    private let url: URL
    private let trailingSilence: Double
    private var feeder: Task<Void, Never>?
    let duration: Double
    var onSpeechEnd: (@Sendable () -> Void)?

    init(url: URL, trailingSilence: Double) {
        self.url = url
        self.trailingSilence = trailingSilence
        let file = try? AVAudioFile(forReading: url)
        duration = file.map { Double($0.length) / $0.processingFormat.sampleRate } ?? 0
    }

    func start(format: AVAudioFormat, into input: AsyncStream<AnalyzerInput>.Continuation) throws {
        let file = try AVAudioFile(forReading: url)
        let fileFormat = file.processingFormat
        guard let converter = AVAudioConverter(from: fileFormat, to: format) else { throw AudioError.noConverter }
        let chunk = AVAudioFrameCount(fileFormat.sampleRate / 10) // 100 ms, like a mic tap
        let total = duration + trailingSilence
        let onSpeechEnd = onSpeechEnd
        nonisolated(unsafe) let reader = file
        feeder = Task.detached {
            let started = ContinuousClock.now
            var fed = 0.0
            var ended = false
            while !Task.isCancelled, fed < total, let buffer = AVAudioPCMBuffer(pcmFormat: fileFormat, frameCapacity: chunk) {
                if fed < self.duration {
                    try? reader.read(into: buffer, frameCount: chunk)
                }
                if buffer.frameLength == 0 { // past the end of the file: silence
                    buffer.frameLength = chunk
                    if let data = buffer.floatChannelData {
                        for c in 0..<Int(fileFormat.channelCount) { data[c].update(repeating: 0, count: Int(chunk)) }
                    }
                    if !ended {
                        ended = true
                        onSpeechEnd?()
                    }
                }
                if let converted = convert(buffer, with: converter, to: format) { input.yield(AnalyzerInput(buffer: converted)) }
                fed += Double(buffer.frameLength) / fileFormat.sampleRate
                try? await Task.sleep(until: started + .seconds(fed), clock: .continuous)
            }
        }
    }

    func stop() { feeder?.cancel() }
}
