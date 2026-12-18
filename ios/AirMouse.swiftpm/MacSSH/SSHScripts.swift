import Foundation

/// SSH 방식에서 맥에 보내는 셸 스크립트와 결과 파싱.
/// 맥 준비물: 원격 로그인 켜기, `brew install m1ddc`, (DDC가 안 되는 모니터용) BetterDisplay + betterdisplaycli
enum SSHScripts {
    /// 비대화형 SSH에는 Homebrew 경로가 없으므로 직접 추가한다
    private static let prelude = """
    export PATH="/opt/homebrew/bin:/usr/local/bin:$PATH"
    D="$HOME/.macremote"
    mkdir -p "$D"
    """

    /// 로그인 셸(zsh)과 상관없이 /bin/sh로 실행되도록 감싼다
    static func wrap(_ body: String) -> String {
        "/bin/sh -c \(quote(prelude + "\n" + body))"
    }

    static func quote(_ value: String) -> String {
        "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    // MARK: - 상태 읽기

    static let state = wrap("""
    echo "HOST=$(scutil --get ComputerName 2>/dev/null)"
    echo "VOL=$(osascript -e 'output volume of (get volume settings)' 2>/dev/null)"
    echo "MUTED=$(osascript -e 'output muted of (get volume settings)' 2>/dev/null)"
    if [ -f "$D/sleep.pid" ] && kill -0 "$(cat "$D/sleep.pid")" 2>/dev/null; then
      echo "SLEEPAT=$(cat "$D/sleep.at")"
    fi
    BD=0
    command -v betterdisplaycli >/dev/null 2>&1 && BD=1
    echo "BD=$BD"
    m1ddc display list 2>/dev/null | while IFS= read -r line; do
      uuid=$(printf '%s' "$line" | sed -n 's/.*(\\([0-9A-Fa-f-]*\\))$/\\1/p')
      name=$(printf '%s' "$line" | sed -n 's/^\\[[0-9]*\\] \\(.*\\) ([0-9A-Fa-f-]*)$/\\1/p')
      [ -z "$uuid" ] && continue
      cur=$(m1ddc display "$uuid" get luminance 2>/dev/null)
      max=$(m1ddc display "$uuid" max luminance 2>/dev/null)
      bd=""
      # 모니터 이름은 m1ddc와 BetterDisplay가 다르게 부를 수 있어 UUID로 찾는다
      [ "$BD" = 1 ] && bd=$(betterdisplaycli get --UUID="$uuid" --brightness 2>/dev/null)
      echo "DISPLAY=$uuid|$name|$cur|$max|$bd"
    done
    # 잠든 맥을 깨울 때 쓰는 네트워크 정보 (기본 경로의 인터페이스)
    IF=$(route -n get default 2>/dev/null | awk '/interface:/{print $2}')
    if [ -n "$IF" ]; then
      echo "ETHER=$(ifconfig "$IF" ether 2>/dev/null | awk '/ether/{print $2}')"
      echo "IP=$(ipconfig getifaddr "$IF" 2>/dev/null)"
      echo "MASK=$(ipconfig getoption "$IF" subnet_mask 2>/dev/null)"
    fi
    echo "WOMP=$(pmset -g 2>/dev/null | awk '$1=="womp"{print $2}')"
    exit 0
    """)

    struct ParsedDisplay {
        var info: DisplayInfo
        /// DDC 최대값 (보통 100)
        var maxValue: Int
    }

    static func parseState(_ output: String) -> (state: RemoteState, displays: [ParsedDisplay]) {
        var values: [String: String] = [:]
        var displays: [ParsedDisplay] = []

        for line in output.split(separator: "\n").map(String.init) {
            guard let eq = line.firstIndex(of: "=") else { continue }
            let key = String(line[..<eq])
            let value = String(line[line.index(after: eq)...]).trimmingCharacters(in: .whitespaces)
            if key == "DISPLAY" {
                if let display = parseDisplay(value) { displays.append(display) }
            } else {
                values[key] = value
            }
        }

        let volume = Int(values["VOL"] ?? "").map { Double($0) / 100 }
        let muted: Bool? = values["MUTED"].flatMap { $0 == "true" ? true : $0 == "false" ? false : nil }
        let sleepAt = TimeInterval(values["SLEEPAT"] ?? "").map { Date(timeIntervalSince1970: $0) }
        let wakeInfo = values["ETHER"].flatMap { mac -> MacWakeInfo? in
            let info = MacWakeInfo(mac: mac, ip: values["IP"].flatMap { $0.isEmpty ? nil : $0 },
                                   mask: values["MASK"].flatMap { $0.isEmpty ? nil : $0 })
            return info.macBytes == nil ? nil : info
        }

        let state = RemoteState(
            macName: values["HOST"] ?? "Mac",
            displays: displays.map(\.info),
            volume: volume,
            muted: muted,
            outputDeviceName: nil,
            scheduledSleep: sleepAt,
            wakeInfo: wakeInfo,
            wakeOnNetwork: values["WOMP"].flatMap { $0 == "1" ? true : $0 == "0" ? false : nil }
        )
        return (state, displays)
    }

    private static func parseDisplay(_ value: String) -> ParsedDisplay? {
        let parts = value.split(separator: "|", omittingEmptySubsequences: false).map {
            String($0).trimmingCharacters(in: .whitespaces)
        }
        guard parts.count >= 5, !parts[0].isEmpty else { return nil }
        let uuid = parts[0], name = parts[1]

        // DDC 읽기 성공 → ddc
        if let current = Int(parts[2]) {
            let maxValue = Int(parts[3]).flatMap { $0 > 0 ? $0 : nil } ?? 100
            let info = DisplayInfo(id: uuid, name: name, method: .ddc, brightness: Double(current) / Double(maxValue))
            return ParsedDisplay(info: info, maxValue: maxValue)
        }
        // DDC 실패 + BetterDisplay 응답 → software (BetterDisplay가 처리)
        if let brightness = parseBetterDisplayValue(parts[4]) {
            return ParsedDisplay(info: DisplayInfo(id: uuid, name: name, method: .software, brightness: brightness), maxValue: 100)
        }
        return ParsedDisplay(info: DisplayInfo(id: uuid, name: name, method: .unavailable, brightness: 1), maxValue: 100)
    }

    /// "0.8" 또는 "80%" 형식 모두 0~1로 변환
    private static func parseBetterDisplayValue(_ raw: String) -> Double? {
        let isPercent = raw.hasSuffix("%")
        guard let number = Double(raw.replacingOccurrences(of: "%", with: "")) else { return nil }
        let value = isPercent || number > 1 ? number / 100 : number
        return min(max(value, 0), 1)
    }

    // MARK: - 명령

    static func setDDCBrightness(uuid: String, raw: Int) -> String {
        wrap("m1ddc display \(quote(uuid)) set luminance \(raw)")
    }

    static func setSoftwareBrightness(uuid: String, value: Double) -> String {
        let percent = Int((value * 100).rounded())
        return wrap("betterdisplaycli set --UUID=\(quote(uuid)) --brightness=\(percent)%")
    }

    static func setVolume(_ value: Double) -> String {
        let percent = Int((min(max(value, 0), 1) * 100).rounded())
        return wrap("osascript -e 'set volume output volume \(percent)'")
    }

    static func setMute(_ muted: Bool) -> String {
        wrap("osascript -e 'set volume output muted \(muted)'")
    }

    /// 출력이 SSH 응답으로 돌아올 시간을 주고 잠든다
    static let sleepNow = wrap("(sleep 1; pmset sleepnow) >/dev/null 2>&1 &")

    /// 사용자가 활동한 것으로 알려 꺼진 화면을 켠다 (다크 웨이크 → 완전히 깨우기)
    static let wakeDisplay = wrap("(caffeinate -u -t 5 >/dev/null 2>&1 &)")

    /// 벽시계 기준으로 기다렸다가 잠든다. 예약 시각을 2분 넘게 지나서 깨어난 경우엔 실행하지 않는다.
    static func scheduleSleep(at date: Date) -> String {
        let at = Int(date.timeIntervalSince1970)
        return wrap("""
        \(cancelBody)
        cat > "$D/sleep.sh" <<'EOF'
        AT="$1"; D="$2"
        while [ "$(date +%s)" -lt "$AT" ]; do sleep 10; done
        LATE=$(( $(date +%s) - AT ))
        rm -f "$D/sleep.pid" "$D/sleep.at"
        [ "$LATE" -le 120 ] && pmset sleepnow
        EOF
        nohup /bin/sh "$D/sleep.sh" \(at) "$D" >/dev/null 2>&1 &
        echo $! > "$D/sleep.pid"
        echo \(at) > "$D/sleep.at"
        """)
    }

    private static let cancelBody = """
    if [ -f "$D/sleep.pid" ]; then kill "$(cat "$D/sleep.pid")" 2>/dev/null; fi
    rm -f "$D/sleep.pid" "$D/sleep.at"
    """

    static let cancelSleep = wrap(cancelBody)

    // MARK: - 미디어

    /// Chrome의 모든 탭에서 영상(넷플릭스, 유튜브 등)을 재생하거나 일시정지한다.
    /// 재생은 한 번이라도 재생했던 영상만 이어서 재생한다.
    /// 맥 준비물: Chrome → 보기 → 개발자 → 'Apple 이벤트의 JavaScript 허용'
    static func media(_ command: MediaCommand) -> String {
        let js: String
        switch command {
        case let .seek(seconds):
            return seek(by: seconds)
        case .pause:
            js = "document.querySelectorAll('video').forEach(function(v){if(!v.paused)v.pause();})"
        case .play:
            js = "document.querySelectorAll('video').forEach(function(v){if(v.paused&&v.currentTime>0)v.play();})"
        }
        return wrap("""
        osascript >/dev/null 2>&1 <<'EOF'
        if application "Google Chrome" is running then
        	tell application "Google Chrome"
        		repeat with w in windows
        			repeat with t in tabs of w
        				execute t javascript "\(js)"
        			end repeat
        		end repeat
        	end tell
        end if
        EOF
        exit 0
        """)
    }

    /// 재생 중인 영상(없으면 한 번이라도 재생한 영상)을 앞뒤로 옮긴다.
    /// 넷플릭스는 video.currentTime을 바꾸면 오류가 나므로 페이지에 script 태그를 넣어 자체 플레이어 API로 이동한다.
    /// (Chrome의 execute javascript는 페이지와 분리된 공간에서 실행돼 netflix 전역 객체에 직접 접근할 수 없다)
    private static func seek(by seconds: Double) -> String {
        wrap("""
        osascript -l JavaScript >/dev/null 2>&1 <<'EOF'
        (function (delta) {
          var chrome = Application("Google Chrome");
          if (!chrome.running()) return;
          var netflix = "(function(){try{var vp=netflix.appContext.state.playerApp.getAPI().videoPlayer;" +
            "var p=vp.getVideoPlayerBySessionId(vp.getAllPlayerSessionIds()[0]);" +
            "p.seek(Math.max(0,p.getCurrentTime()+" + (delta * 1000) + "));}catch(e){}})()";
          function js(mode) {
            return "(function(){" +
              "var vs=[].slice.call(document.querySelectorAll('video')).filter(function(v){return v.currentTime>0&&(" + (mode === "any") + "||!v.paused);});" +
              "if(!vs.length)return false;" +
              "if(location.hostname.indexOf('netflix.com')>=0){var s=document.createElement('script');s.textContent=" + JSON.stringify(netflix) + ";document.documentElement.appendChild(s);s.remove();}" +
              "else vs.forEach(function(v){v.currentTime=Math.max(0,v.currentTime+" + delta + ");});" +
              "return true;})()";
          }
          ["playing", "any"].some(function (mode) {
            var done = false;
            chrome.windows().forEach(function (w) {
              w.tabs().forEach(function (t) {
                try { if (t.execute({ javascript: js(mode) })) done = true; } catch (e) {}
              });
            });
            return done;
          });
        })(\(seconds));
        EOF
        exit 0
        """)
    }

    // MARK: - 창

    enum WindowAction: String {
        case toggleFullscreen
        case moveToNextScreen
    }

    /// 영상이 있는 Chrome 창(없으면 맨 앞 창)의 전체화면을 전환하거나 다음 모니터로 옮긴다.
    /// 전체화면은 macOS 손쉬운 사용 권한(sshd-keygen-wrapper)이 필요하다.
    static func chromeWindow(_ action: WindowAction) -> String {
        wrap("""
        osascript -l JavaScript >/dev/null 2>&1 <<'EOF'
        ObjC.import("AppKit");
        (function (action) {
          var chrome = Application("Google Chrome");
          if (!chrome.running()) return;
          var wins = chrome.windows(), win = wins[0];
          for (var i = 0; i < wins.length; i++) {
            try { if (wins[i].activeTab().execute({ javascript: "!!document.querySelector('video')" })) { win = wins[i]; break; } } catch (e) {}
          }
          if (!win) return;

          // 손쉬운 사용 쪽 창 제목은 "탭 제목 - 오디오 재생 - Chrome - 프로필"처럼 길어서 앞부분으로 찾는다
          function axWindow() {
            var name = win.name(), list = Application("System Events").processes["Google Chrome"].windows(), first = null;
            for (var i = 0; i < list.length; i++) {
              if (list[i].subrole() !== "AXStandardWindow") continue;
              if (list[i].name().indexOf(name) === 0) return list[i];
              if (!first) first = list[i];
            }
            return first;
          }
          function isFull() { var ax = axWindow(); return !!ax && ax.attributes["AXFullScreen"].value(); }
          function setFull(on) { var ax = axWindow(); if (ax) ax.attributes["AXFullScreen"].value = on; }

          if (action === "toggleFullscreen") { setFull(!isFull()); return; }

          // NSScreen은 왼쪽 아래 원점, Chrome bounds는 주 모니터 왼쪽 위 원점
          var list = $.NSScreen.screens, h0 = list.objectAtIndex(0).frame.size.height, screens = [];
          for (var i = 0; i < list.count; i++) {
            var f = list.objectAtIndex(i).frame, v = list.objectAtIndex(i).visibleFrame;
            screens.push({
              frame: { x: f.origin.x, y: h0 - (f.origin.y + f.size.height), w: f.size.width, h: f.size.height },
              visible: { x: v.origin.x, y: h0 - (v.origin.y + v.size.height), w: v.size.width, h: v.size.height }
            });
          }
          if (screens.length < 2) return;

          // 전체화면 창은 옮길 수 없으므로 잠시 풀었다가 옮긴 뒤 다시 켠다
          var wasFull = false;
          try { wasFull = isFull(); } catch (e) {}
          if (wasFull) { setFull(false); delay(1.5); }

          var b = win.bounds(), cx = b.x + b.width / 2, cy = b.y + b.height / 2, cur = 0;
          screens.forEach(function (s, i) {
            var f = s.frame;
            if (cx >= f.x && cx < f.x + f.w && cy >= f.y && cy < f.y + f.h) cur = i;
          });
          var from = screens[cur].visible, to = screens[(cur + 1) % screens.length].visible;
          var w = Math.min(to.w, b.width * to.w / from.w), h = Math.min(to.h, b.height * to.h / from.h);
          var x = to.x + (b.x - from.x) * to.w / from.w, y = to.y + (b.y - from.y) * to.h / from.h;
          x = Math.max(to.x, Math.min(x, to.x + to.w - w));
          y = Math.max(to.y, Math.min(y, to.y + to.h - h));
          win.bounds = { x: Math.round(x), y: Math.round(y), width: Math.round(w), height: Math.round(h) };

          if (wasFull) { delay(0.5); setFull(true); }
        })("\(action.rawValue)");
        EOF
        exit 0
        """)
    }
}
