import Foundation

/// Fast screenshots: Candy runs a ready-made capture command on the PC itself through
/// OpenCode's shell API, so no model is involved. The AI prompt in `Screenshots` is the fallback.
enum DirectShot {
    enum HostOS: Equatable { case windows, mac, linux }

    enum Outcome: Equatable {
        case ok(url: String?)
        /// The capture worked but came back black (screen locked or asleep).
        case black
        /// No dev server answered on the usual ports.
        case noApp
        /// No Edge or Chrome to take the picture with.
        case noBrowser
        /// Antivirus refused to run the command; the agent has to do it.
        case blocked
        case failed(String)
    }

    /// Dev-server ports tried in order, after the one remembered for the project.
    static let ports = [3000, 5173, 8080, 4200, 8000, 5000, 3001, 4321, 8081, 19006, 8888]

    static func detect(directory: String?) -> HostOS {
        guard let directory = directory?.trimmed(), !directory.isEmpty else { return .windows }
        if directory.range(of: #"^[A-Za-z]:[\\/]"#, options: .regularExpression) != nil || directory.contains("\\") {
            return .windows
        }
        return directory.hasPrefix("/Users/") ? .mac : .linux
    }

    /// Where the picture is saved, relative to the project. Screens are JPEG (smaller, faster to send).
    static func newPath(_ kind: ShotKind, os: HostOS, now: Millis = nowMillis()) -> String {
        let ext = kind == .screen && os == .mac ? "jpg" : "png"
        return ".candy/shots/\(now)-\(kind.tag).\(ext)"
    }

    /// The URLs to try for the app: the remembered one first, then localhost on common ports.
    static func candidateURLs(saved: String?) -> [String] {
        var urls: [String] = []
        if let saved, isSafeURL(saved) { urls.append(saved) }
        for port in ports {
            let url = "http://localhost:\(port)"
            if !urls.contains(url) { urls.append(url) }
        }
        return urls
    }

    static func isSafeURL(_ url: String) -> Bool {
        url.range(of: #"^https?://[A-Za-z0-9.\-]+(:[0-9]{1,5})?(/[A-Za-z0-9._~/\-]*)?$"#, options: .regularExpression) != nil
    }

    static func timeoutMs(_ kind: ShotKind) -> Int { kind == .app ? 60_000 : 40_000 }

    /// The shell command for OpenCode's shell API.
    static func command(_ kind: ShotKind, os: HostOS, path: String, urls: [String]) -> String {
        let safeURLs = urls.filter(isSafeURL)
        switch os {
        case .windows:
            // OpenCode runs commands with PowerShell on Windows, so the script is sent as plain text.
            // (Encoded commands and native API calls look like malware to antivirus and get blocked.)
            return kind == .screen ? windowsScreen(path) : windowsApp(path, urls: safeURLs)
        case .mac, .linux:
            return kind == .screen ? unixScreen(path, mac: os == .mac) : unixApp(path, urls: safeURLs)
        }
    }

    static func parse(_ output: String) -> Outcome {
        let lines = output.components(separatedBy: .newlines).map { $0.trimmed() }
        let url = lines.first { $0.hasPrefix("CANDY_URL=") }.map { String($0.dropFirst("CANDY_URL=".count)) }
        if output.contains("ScriptContainedMaliciousContent") || output.contains("malicious content") { return .blocked }
        if lines.contains("CANDY_OK") { return .ok(url: url) }
        if lines.contains("CANDY_BLACK") { return .black }
        if lines.contains("CANDY_NOAPP") { return .noApp }
        if lines.contains("CANDY_NOBROWSER") { return .noBrowser }
        if let error = lines.first(where: { $0.hasPrefix("CANDY_ERR") }) {
            let message = String(error.dropFirst("CANDY_ERR".count)).trimmed()
            return .failed(message.isEmpty ? "The capture failed." : message)
        }
        let tail = lines.filter { !$0.isEmpty }.suffix(3).joined(separator: " ")
        if tail.isEmpty { return .failed("The capture didn't finish.") }
        return .failed("The capture didn't finish: " + String(tail.prefix(200)))
    }

    // MARK: Scripts

    private static func windowsPath(_ path: String) -> String {
        path.replacingOccurrences(of: "/", with: "\\").replacingOccurrences(of: "'", with: "''")
    }

    // Windows scripts stay deliberately plain: Defender's script scanner blocks screen captures
    // that also resize, re-encode or sample pixels, but lets this classic form through.
    // PowerShell isn't DPI-aware, so with display scaling (125%, 150%…) the screen size it reports
    // is scaled down; Windows' applied DPI turns it back into real pixels for a full capture.
    private static func windowsScreen(_ path: String) -> String {
        """
        Add-Type -AssemblyName System.Windows.Forms
        Add-Type -AssemblyName System.Drawing
        $out = Join-Path (Get-Location) '\(windowsPath(path))'
        New-Item -ItemType Directory -Force -Path (Split-Path $out) | Out-Null
        $bounds = [System.Windows.Forms.Screen]::PrimaryScreen.Bounds
        $scale = 1.0
        $probe = [System.Drawing.Graphics]::FromHwnd([IntPtr]::Zero)
        if ($probe.DpiX -eq 96) {
          $applied = (Get-ItemProperty -Path 'HKCU:\\Control Panel\\Desktop\\WindowMetrics' -Name AppliedDPI -ErrorAction SilentlyContinue).AppliedDPI
          if ($applied -gt 96) { $scale = $applied / 96 }
        }
        $probe.Dispose()
        $width = [int][Math]::Round($bounds.Width * $scale)
        $height = [int][Math]::Round($bounds.Height * $scale)
        $bitmap = New-Object System.Drawing.Bitmap($width, $height)
        $graphics = [System.Drawing.Graphics]::FromImage($bitmap)
        $graphics.CopyFromScreen(0, 0, 0, 0, (New-Object System.Drawing.Size($width, $height)))
        $bitmap.Save($out, [System.Drawing.Imaging.ImageFormat]::Png)
        $graphics.Dispose()
        $bitmap.Dispose()
        if (Test-Path $out) { 'CANDY_OK' } else { 'CANDY_ERR The screenshot was not saved.' }
        """
    }

    private static func windowsApp(_ path: String, urls: [String]) -> String {
        let list = urls.map { "'\($0)'" }.joined(separator: ", ")
        return """
        try {
          $out = Join-Path (Get-Location) '\(windowsPath(path))'
          New-Item -ItemType Directory -Force -Path (Split-Path $out) | Out-Null
          $url = $null
          foreach ($u in @(\(list))) {
            $uri = [Uri]$u
            $client = New-Object System.Net.Sockets.TcpClient
            try { if ($client.ConnectAsync($uri.Host, $uri.Port).Wait(250) -and $client.Connected) { $url = $u } } catch {} finally { $client.Close() }
            if ($url) { break }
          }
          if (-not $url) { 'CANDY_NOAPP' }
          else {
            'CANDY_URL=' + $url
            $browser = @(
              (${env:ProgramFiles(x86)} + '\\Microsoft\\Edge\\Application\\msedge.exe'),
              ($env:ProgramFiles + '\\Microsoft\\Edge\\Application\\msedge.exe'),
              ($env:ProgramFiles + '\\Google\\Chrome\\Application\\chrome.exe'),
              ($env:LOCALAPPDATA + '\\Google\\Chrome\\Application\\chrome.exe')
            ) | Where-Object { Test-Path $_ } | Select-Object -First 1
            if (-not $browser) { 'CANDY_NOBROWSER' }
            else {
              $q = [char]34
              $dataDir = Join-Path $env:TEMP 'candy-shot-browser'
              $flags = @('--headless=new', '--disable-gpu', '--hide-scrollbars', '--no-first-run', '--no-default-browser-check',
                ('--user-data-dir=' + $q + $dataDir + $q), '--window-size=390,844', '--force-device-scale-factor=2',
                '--virtual-time-budget=5000', ('--screenshot=' + $q + $out + $q), $url)
              Start-Process -FilePath $browser -ArgumentList $flags -Wait -WindowStyle Hidden
              if (Test-Path $out) { 'CANDY_OK' } else { 'CANDY_ERR The browser did not save a screenshot.' }
            }
          }
        } catch {
          'CANDY_ERR ' + $_.Exception.Message
        }
        """
    }

    private static func shellQuote(_ value: String) -> String {
        "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    private static let unixPrelude =
        "mkdir -p .candy/shots\n" +
        "if [ -f .gitignore ] && ! grep -qE '^\\.candy/?$' .gitignore; then printf '\\n.candy/\\n' >> .gitignore; fi\n"

    private static func unixScreen(_ path: String, mac: Bool) -> String {
        let p = shellQuote(path)
        let capture = mac
            ? "screencapture -x -t jpg \(p) && sips -Z 1600 \(p) >/dev/null 2>&1"
            : "gnome-screenshot -f \(p) 2>/dev/null || grim \(p) 2>/dev/null || import -window root \(p) 2>/dev/null"
        let hint = mac ? "Allow Screen Recording for the app running OpenCode." : "No screenshot tool found."
        return unixPrelude + capture + "\n" +
            "if [ -s \(p) ]; then echo CANDY_OK; else echo \(shellQuote("CANDY_ERR " + hint)); fi"
    }

    private static func unixApp(_ path: String, urls: [String]) -> String {
        let p = shellQuote(path)
        let list = urls.map(shellQuote).joined(separator: " ")
        let browsers = [
            "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome",
            "/Applications/Microsoft Edge.app/Contents/MacOS/Microsoft Edge",
            "/Applications/Chromium.app/Contents/MacOS/Chromium",
            "google-chrome", "chromium", "chromium-browser", "microsoft-edge",
        ].map(shellQuote).joined(separator: " ")
        return unixPrelude + """
        url=''
        for u in \(list); do if curl -s -o /dev/null --max-time 0.4 "$u"; then url="$u"; break; fi; done
        if [ -z "$url" ]; then echo CANDY_NOAPP; exit 0; fi
        echo "CANDY_URL=$url"
        b=''
        for c in \(browsers); do if [ -x "$c" ] || command -v "$c" >/dev/null 2>&1; then b="$c"; break; fi; done
        if [ -z "$b" ]; then echo CANDY_NOBROWSER; exit 0; fi
        "$b" --headless=new --disable-gpu --hide-scrollbars --no-first-run --user-data-dir="${TMPDIR:-/tmp}/candy-shot-browser" --window-size=390,844 --force-device-scale-factor=2 --virtual-time-budget=5000 --screenshot="$PWD/\(path)" "$url" >/dev/null 2>&1
        if [ -s \(p) ]; then echo CANDY_OK; else echo 'CANDY_ERR The browser did not save a screenshot.'; fi
        """
    }
}
