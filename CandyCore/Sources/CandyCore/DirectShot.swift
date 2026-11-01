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
        let ext = kind == .screen && os != .linux ? "jpg" : "png"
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
            let script = kind == .screen ? windowsScreen(path) : windowsApp(path, urls: safeURLs)
            return "powershell.exe -NoProfile -NonInteractive -ExecutionPolicy Bypass -EncodedCommand " + encodedPowerShell(script)
        case .mac, .linux:
            return kind == .screen ? unixScreen(path, mac: os == .mac) : unixApp(path, urls: safeURLs)
        }
    }

    /// PowerShell's -EncodedCommand takes base64 of UTF-16LE text, which survives any outer shell.
    static func encodedPowerShell(_ script: String) -> String {
        var bytes: [UInt8] = []
        bytes.reserveCapacity(script.utf16.count * 2)
        for unit in script.utf16 {
            bytes.append(UInt8(unit & 0xFF))
            bytes.append(UInt8(unit >> 8))
        }
        return Data(bytes).base64EncodedString()
    }

    static func parse(_ output: String) -> Outcome {
        let lines = output.components(separatedBy: .newlines).map { $0.trimmed() }
        let url = lines.first { $0.hasPrefix("CANDY_URL=") }.map { String($0.dropFirst("CANDY_URL=".count)) }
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

    private static let windowsPrelude = #"""
    $ErrorActionPreference = 'Stop'
    $ProgressPreference = 'SilentlyContinue'
    if ((Test-Path .gitignore) -and -not (Select-String -Path .gitignore -Pattern '^\.candy[\\/]?$' -Quiet)) { Add-Content -Path .gitignore -Value "`n.candy/" }
    """#

    private static func windowsScreen(_ path: String) -> String {
        windowsPrelude + "\n" + #"""
        try {
          $out = Join-Path (Get-Location) '\#(windowsPath(path))'
          New-Item -ItemType Directory -Force -Path (Split-Path $out) | Out-Null
          Add-Type -AssemblyName System.Windows.Forms, System.Drawing
          Add-Type -Namespace CandyShot -Name Dpi -MemberDefinition '[DllImport("user32.dll")] public static extern bool SetProcessDPIAware();'
          [CandyShot.Dpi]::SetProcessDPIAware() | Out-Null
          $b = [System.Windows.Forms.Screen]::PrimaryScreen.Bounds
          $full = New-Object System.Drawing.Bitmap $b.Width, $b.Height
          $g = [System.Drawing.Graphics]::FromImage($full)
          $g.CopyFromScreen($b.Location, [System.Drawing.Point]::Empty, $b.Size)
          $g.Dispose()
          $w = [Math]::Min(1600, $b.Width)
          $h = [int]($b.Height * $w / $b.Width)
          $small = New-Object System.Drawing.Bitmap $w, $h
          $g = [System.Drawing.Graphics]::FromImage($small)
          $g.InterpolationMode = [System.Drawing.Drawing2D.InterpolationMode]::HighQualityBicubic
          $g.DrawImage($full, 0, 0, $w, $h)
          $g.Dispose()
          $dark = $true
          foreach ($i in 1..24) {
            $px = $small.GetPixel([int]($w * $i / 25), [int]($h * (($i * 7) % 25) / 25))
            if (($px.R + $px.G + $px.B) -gt 30) { $dark = $false; break }
          }
          $jpeg = [System.Drawing.Imaging.ImageCodecInfo]::GetImageEncoders() | Where-Object { $_.MimeType -eq 'image/jpeg' }
          $params = New-Object System.Drawing.Imaging.EncoderParameters 1
          $params.Param[0] = New-Object System.Drawing.Imaging.EncoderParameter ([System.Drawing.Imaging.Encoder]::Quality), ([long]82)
          $small.Save($out, $jpeg, $params)
          if ($dark) { 'CANDY_BLACK' } else { 'CANDY_OK' }
        } catch {
          'CANDY_ERR ' + $_.Exception.Message
          exit 1
        }
        """#
    }

    private static func windowsApp(_ path: String, urls: [String]) -> String {
        let list = urls.map { "'\($0)'" }.joined(separator: ", ")
        return windowsPrelude + "\n" + #"""
        try {
          $out = Join-Path (Get-Location) '\#(windowsPath(path))'
          New-Item -ItemType Directory -Force -Path (Split-Path $out) | Out-Null
          $url = $null
          foreach ($u in @(\#(list))) {
            $uri = [Uri]$u
            $client = New-Object System.Net.Sockets.TcpClient
            try { if ($client.ConnectAsync($uri.Host, $uri.Port).Wait(250) -and $client.Connected) { $url = $u } } catch {} finally { $client.Close() }
            if ($url) { break }
          }
          if (-not $url) { 'CANDY_NOAPP'; exit 0 }
          'CANDY_URL=' + $url
          $browser = @(
            "${env:ProgramFiles(x86)}\Microsoft\Edge\Application\msedge.exe",
            "$env:ProgramFiles\Microsoft\Edge\Application\msedge.exe",
            "$env:ProgramFiles\Google\Chrome\Application\chrome.exe",
            "$env:LOCALAPPDATA\Google\Chrome\Application\chrome.exe"
          ) | Where-Object { $_ -and (Test-Path $_) } | Select-Object -First 1
          if (-not $browser) { 'CANDY_NOBROWSER'; exit 0 }
          $dataDir = Join-Path $env:TEMP 'candy-shot-browser'
          $flags = @('--headless=new', '--disable-gpu', '--hide-scrollbars', '--no-first-run', '--no-default-browser-check',
            "--user-data-dir=`"$dataDir`"", '--window-size=390,844', '--force-device-scale-factor=2',
            '--virtual-time-budget=5000', "--screenshot=`"$out`"", $url)
          Start-Process -FilePath $browser -ArgumentList $flags -Wait -WindowStyle Hidden
          if (Test-Path $out) { 'CANDY_OK' } else { 'CANDY_ERR The browser did not save a screenshot.'; exit 1 }
        } catch {
          'CANDY_ERR ' + $_.Exception.Message
          exit 1
        }
        """#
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
