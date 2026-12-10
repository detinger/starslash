# ADR 0005 — Embedded Ghostty terminal (Phase 0 feasibility gate)

- **Status:** Gate passed for the automated terminal subset (2026-12-08). Interactive items (IME, mouse selection, real typing, interactive agent session, signing/hardened runtime) are still open; see the manual checklist. Proposed for adoption behind a `TerminalAdapter`.
- **Scope:** PLAN §5, §8 item 2 and the Ghostty bullets in §12. This ADR covers the terminal only. Editor, preview, export and storage have their own gates.
- **Spike:** `Spikes/GhosttyTerminal/` is a standalone SwiftPM package. It is not referenced by the root `Package.swift`, and the app does not import it.
- **Evidence:** `Spikes/GhosttyTerminal/results/` holds `run.txt`/`selftest.log`, the env/size/status captures and the PNG screenshots `t5-iosurface.png` and `t10-vim.png`.

## Decision

Embed Ghostty through **libghostty-spm, pinned exactly**, and use its **`.exec` backend**. With `.exec`, Ghostty's own termio allocates the PTY and spawns the user's login shell. Wrap it in a StarSlash `TerminalAdapter`, sketched at the end of this ADR. The host adds a **session reaper** on teardown, because Ghostty's own teardown leaves background jobs orphaned (finding F1). Choice under PLAN §5: **maintain a pinned integration**. A temporary external Ghostty launch is not needed. No other terminal is substituted.

## What was evaluated

| Item | Value |
|---|---|
| Wrapper | `https://github.com/Lakr233/libghostty-spm`, tag **`2.2.2026120701`** = commit **`54ceb7386c124b215b90793d21d7157bfac7e797`** (released 2026-12-07), pinned with `exact:` |
| Binary target | `libghostty` → `https://github.com/Lakr233/libghostty-spm/releases/download/upstream.e92100b9874c/GhosttyKit.xcframework.zip`, 82,667,714 bytes, SwiftPM checksum / SHA-256 **`a80aeef0fe520f19d394a0cb692ec02070e7a63987d6fc3305d7bb1ca6dc97aa`**. Verified locally with `swift package compute-checksum` and `shasum -a 256`; it matches the GitHub release asset digest. |
| Upstream source of the binary | `ghostty-org/ghostty` commit **`e92100b9874c33aa8a1d6b27304a19758ca42e04`** (main, 2026-12-07, "flatpak: fix FD passing to host command (#15489)"), tree `1800eeff…`. It is a main-branch snapshot, not a tagged release. The wrapper's patch stack (23 patches in `Patches/ghostty/`) is applied; `Headers/Licenses/ghostty/source.patch` (5,553 lines, sha256 `ffbcad44…`) records the diff. The manifest names wrapper build commit `3f02c82c5b99…`. |
| Transitive dependency | `https://github.com/Lakr233/DisplayLink.git` **3.0.1** = `41bea2661e04bebcb1c4f15fc0b6197850100fdd` (MIT). Upstream declares `from: 3.0.1`; the spike pins it with `exact:`, which triggers a harmless "unused dependency" warning. |
| XCFramework slices | macos-arm64_x86_64 (static `libghostty.a`, 43 MB fat), ios-arm64, ios-sim, maccatalyst, xros, xros-sim. We need only the macOS arm64 slice. |
| Build flags (per wrapper README) | `-Dapp-runtime=none`, no custom shaders (glslang/spirv-cross), no ImGui inspector, no Sentry, no exe. The wrapper adds a host-managed I/O backend, a history replay call and smooth-scroll patches. |
| Provenance | Built on GitHub Actions. **No SLSA/GitHub build attestation**: `gh attestation verify` returns 404. Trust rests on the checksum, the manifest and a rebuild from source (`./build.sh --ref <sha>`, Zig 0.17.1, Xcode Metal toolchain). We did not attempt a reproducible rebuild in this spike. |
| Reference point | Installed `/Applications/Ghostty.app` is **1.4.0** (build 18457); upstream tag `v1.4.0` = `ce787fc1…`. The embedded core is ahead of 1.4.0, taken from main on 2026-12-07. Ghostty.app was not modified. |
| Toolchain | Xcode 27.2 (27B52), Apple Swift 6.4.2, arm64 macOS 27.2. The wrapper requires tools 6.2 and builds cleanly in Swift 6 language mode. |
| Footprint | Release `GhosttySpike` is 9.7 MB, statically linked with only system frameworks (Metal, QuartzCore, CoreText, Carbon, IOSurface, SwiftUI, …). The resource bundle `GhosttyKit_GhosttyTerminal.bundle` is 124 KB (terminfo plus shell integration). |

SwiftPM also caches downloaded artifacts in `~/Library/Caches/org.swift.swiftpm/artifacts/`; that is its default behaviour. Nothing was installed system-wide.

### Upstream API status

- `include/ghostty.h` at the pinned commit opens with: *"Ghostty's internal embedder API, a.k.a. 'libghostty-internal' … tailored to the needs of the macOS app and not designed for external use … External embedders should instead use `libghostty-vt`."* There is **no stability promise**. The wrapper absorbs this API and patches it.
- `PACKAGING-LIBGHOSTTY.md` now documents **libghostty-vt** only (tags `vt-1.0.0`…`vt-1.0.2`, signed source tarballs, Zig 0.17). libghostty-vt is a VT parser/state library with no renderer, PTY or AppKit view. Using it alone would mean writing a renderer, input/IME layer and PTY host, which amounts to building a new terminal.
- Other public embeddings: `ghostty-org/ghostling` is the official minimal C/raylib demo on libghostty-vt, not production. `manaflow-ai/cmux` is a large macOS app on its own Ghostty integration; it is an app, not a library, and GitHub reports its license as "Other". Mux0, Kooky, con-terminal and Ghostel are apps on libghostty. libghostty-spm is the only reusable SwiftPM package with an AppKit view that we found. It is single-maintainer, has 131 stars, and has shipped weekly releases tracking upstream main.

## Observed architecture (`.exec` backend)

```
GhosttySpike (host, uid user)
 └─ /usr/bin/login -q -flp $USER /bin/bash --noprofile --norc -c "exec -l /bin/zsh"   (setuid root, session leader, pgid=self)
     └─ -/bin/zsh   (interactive login shell, own pgrp, controlling tty /dev/ttysNNN)
         └─ jobs …  (own pgrps; fg pgrp is the tty's tpgid)
```

This is exactly how upstream Ghostty.app launches shells on macOS. Ghostty also sets `TERM=xterm-ghostty`, `TERMINFO=<bundle>/terminfo`, `GHOSTTY_RESOURCES_DIR=<bundle>/Ghostty`, `TERM_PROGRAM=ghostty` and `COLORTERM=truecolor`, plus the host's `envVars`. It injects the wrapper's MIT zsh integration via `ZDOTDIR`, and the user's own `.zshrc` still loads; the prompt, plugins and syntax highlighting all worked.

## Responsibility ownership

| Responsibility | Owner | Notes / evidence |
|---|---|---|
| PTY allocation, read/write threads | **Ghostty** (termio Exec) | `openpty`; IO threads inside libghostty |
| Shell spawn, login, argv/env | **Ghostty**, host supplies cwd, `envVars` and an optional `command` | Default = user's login shell through `/usr/bin/login`. `TerminalSurfaceOptions.workingDirectory/envVars/command/waitAfterCommand` |
| cwd | Host chooses, Ghostty applies | Verified with a path containing spaces, é and ✱ |
| Resize → `TIOCSWINSZ` + SIGWINCH | **Ghostty/wrapper** (view layout → surface size → PTY) | Verified, grow and shrink |
| Foreground process group, job control signals | **Kernel tty + shell** | Ghostty writes ^C/^Z bytes; the tty line discipline signals the fg pgrp. `foregroundPid`/`ttyName` work on this build, although wrapper doc comments say they are stubs (stale). |
| Keyboard, key encoding (legacy/kitty), IME (`NSTextInputClient`) | **Wrapper** (`AppTerminalView`) plus Ghostty key encoder | Programmatic keys verified. IME/real typing are manual. |
| Mouse, selection, mouse reporting, links | **Wrapper/Ghostty** | Host policy hook `onOpenURL`/`TerminalSurfaceOpenURLHandlingDelegate`. By default Ghostty on macOS refuses links found in terminal output. Manual. |
| Clipboard incl. OSC 52 | **Ghostty** asks, **host** decides | Config `clipboard-read/write = ask` plus `TerminalSurfaceClipboardConfirmationDelegate`. Without the delegate, a program's OSC 52 read/write is **denied silently**, which is a safe default. Paste protection is built in. Manual. In the app (2026-12-09): `ClipboardConfirmations` asks one request at a time as a sheet, Deny/Cancel as the default button, with Always Allow in This Terminal for OSC 52 (never for pastes). Finding: set as the AppKit view's delegate without this protocol, the bridge denied pastes flagged by paste protection too, not only OSC 52. |
| Scrollback, search, prompt jumps | **Ghostty** | `scrollback-limit` config; `search:` binding actions; OSC 133 from the wrapper's integration |
| Rendering (Metal, CoreText, fonts) | **Ghostty**, with the wrapper driving DisplayLink | Rendering pauses while the window is occluded. `cacheDisplay` snapshots can be stale; reading the presented `IOSurface` is reliable (spike `presentedSurfacePNG`). |
| Config/themes | **Host** via `TerminalController`; user `~/.config/ghostty` is **not read** | Test and support a chosen subset of options and themes (`GhosttyTheme`, 485 iTerm2 schemes, MIT). |
| Title, pwd (OSC 2/7), bell, notifications, command finished | Ghostty emits, **host** consumes through delegates | pwd/OSC 7 verified |
| Teardown: hang up shell | **Ghostty** (`ghostty_surface_free` → close PTY, `killpg(login pgid, SIGHUP)`) | Idle and fg-job cases pass |
| Teardown: background jobs, last-resort kill | **Host** (`SessionReaper`) | Required. See F1. |
| Shell exit → close pane | Ghostty → `TerminalSurfaceCloseDelegate` → **host** | Verified with Ctrl-D |

## Measured results (`swift run GhosttySpike --selftest`, final run 2026-12-08 20:04 UTC: 48 PASS, 0 FAIL)

| # | Check | Result |
|---|---|---|
| T1 | Real zsh under PTY. Child exists, is `-/bin/zsh` (login), has controlling tty `/dev/ttys002`, leads its own pgrp; wrapper `foregroundPid`/`ttyName` match `ps` | PASS. Shell up about 0.7–0.8 s after window creation, including the user's rc files |
| T2 | `TERM=xterm-ghostty`, terminfo resolvable (`infocmp`), cwd with spaces/Unicode, interactive+login, host env var injected, `$COLUMNS/$LINES` and `stty size` equal the Ghostty grid (96×27); output read back from Ghostty's own grid (`select_all` + `readSelection`), including CJK | PASS |
| T3 | Window resize: grid 96×27 → 145×37, `stty size` = `37 145`, zsh `$COLUMNS` updated (SIGWINCH); shrink to 74×21 follows | PASS |
| T4 | `sleep 100` is the tty's fg pgrp; `sendKey(.c, .ctrl)` kills it, shell survives, `$?`=130. `sendKey(.z, .ctrl)` stops `sleep 101` (stat `T`, `jobs` shows "suspended"), `kill -9 %1` cleans up | PASS |
| T5 | Rendering: truecolor, bold, ✓, 漢字, emoji, Nerd-Font powerline prompt (`results/t5-iosurface.png`) | PASS (visually checked). `screencapture -l` needs Screen Recording TCC and produced nothing. |
| T6 | Free surface with idle shell → login and zsh gone, no ppid-1 orphans | PASS |
| T7a | Close window while `sleep 201 &` (bg) and `sleep 202` (fg) run, **Ghostty only** | **Shell and fg die; bg job survives, reparented to launchd (ppid 1).** Reproduced on every run. |
| T7b | Same, with the host `SessionReaper` (snapshot tty members before free, SIGHUP after 300 ms, SIGKILL after 1.5 s; PID-reuse guarded by start time) | PASS, nothing survives |
| T8 | Ctrl-D at the prompt → shell exits, `terminalDidClose(processAlive:false)`, reaped, no zombies | PASS |
| T10 | Full-screen TUI: `vim` in the alternate screen with line numbers and Unicode (`results/t10-vim.png`); resize while running; quit via typed `Esc : q ! Enter`; primary screen restored | PASS |
| T11 | Agent CLIs resolvable from the embedded login shell's PATH: `claude 2.1.332 (Claude Code)`, `codex-cli 0.174.0`; gemini not installed | PASS. Version check only; interactive agent use is manual. |
| T9 | **20× create/destroy** (alternating explicit free and window close): 20/20 shells started, 60 tracked PIDs all dead, no new ppid-1 zsh/login/sleep, no zombies, no descendants left; 25–28 s total | PASS |
| — | Host process killed by SIGTERM or SIGKILL with a live shell → login and zsh die (kernel closes the PTY master) | PASS (idle shell; bg jobs presumably survive as in F1) |

## Findings and risks

- **F1. Background jobs survive teardown.** Ghostty's `killPid` sends `killpg(getpgid(child), SIGHUP)`, but the child is setuid-root `/usr/bin/login`, so the call fails with EPERM. Upstream code explicitly ignores that on Darwin. Cleanup then relies on the PTY hangup, which reaches the shell and the fg pgrp but not bg job pgrps. This is the same code as Ghostty.app, so it presumably behaves the same; we did not verify that against the app. Mitigation: host `SessionReaper`, verified in T7b. Optionally show a "running jobs" confirmation before close; `ghostty_surface_needs_confirm_quit` exists.
- **F2. Internal, unstable upstream API.** `ghostty.h` is explicitly internal, and the wrapper carries 23 patches against main. Every bump can break. Mitigations: exact pin, adapter boundary, this spike's selftest as the bump regression suite, and a documented rebuild path (`build.sh --ref`).
- **F3. Single-maintainer third-party wrapper with weekly releases from upstream *main*, not from tagged releases.** There is no provenance attestation. Mitigations: review the diff per bump, record checksums, budget to fork or vendor the wrapper (MIT), and rebuild the XCFramework ourselves before release (P0 freeze or SBOM step).
- **F4. setuid `/usr/bin/login` in the process tree.** As a consequence, the shell's environment cannot be read with `ps -E` (P_SUGID), and the host cannot signal login (it is root-owned). login also writes utmpx and lastlog entries. Hardened runtime and notarization effects are untested. `command` can bypass login (for example `direct:/bin/zsh -l`); this was not evaluated.
- **F5. `TERMINFO` points into the app bundle and `TERM=xterm-ghostty`.** Remote ssh hosts may lack the entry. Upstream offers the `term` config and ssh integration features; the wrapper's zsh integration does not implement ssh-terminfo. Decide a `term` policy in settings.
- **F6. The wrapper's doc comments are stale** in places (foregroundPid/ttyName described as "always nil on 1.3.1"; they work at this pin). Trust tests, not comments.
- **F7. Rendering pauses when occluded,** and `snapshotImage()` (`cacheDisplay`) can return a stale frame. Use IOSurface readback for tests or thumbnails.
- **F8. User Ghostty config is not inherited.** That is by design and matches PLAN ("test supported options rather than promising every standalone-app preference").
- **Not evaluated:** host-managed I/O backend with our own `forkpty` (not needed, since `.exec` gives a real PTY; it remains the fallback if F1/F4 become blocking), splits, multiple windows sharing one `TerminalController` concurrently, memory per surface, throughput, Intel.

## Licenses found (planning input; full inventory at P0 freeze)

| Component | License | Source of finding |
|---|---|---|
| libghostty-spm wrapper (Swift sources, scripts) | MIT, © 2026 @Lakr233 | `LICENSE`, also shipped as `Headers/Licenses/libghostty-spm/LICENSE` |
| Ghostty core (in `libghostty.a`) | MIT, © 2024 Mitchell Hashimoto, Ghostty contributors | `Headers/Licenses/ghostty/LICENSE` (sha256 `38621187…`) |
| Shell integration shipped (`Resources/Ghostty/shell-integration/{zsh,bash}`) | MIT, **written from scratch by the wrapper author**; headers state it is not derived from Ghostty's/Kitty's GPLv3 scripts | File headers and README. **Upstream Ghostty's own bash/zsh/fish/elvish/nushell integration is not shipped.** |
| `bash-preexec.sh` (vendored) | MIT | `LICENSE-bash-preexec.md` |
| `terminfo/x/xterm-ghostty` | MIT (compiled from Ghostty `src/terminfo/ghostty.zig`) | README |
| GhosttyTheme (485 schemes; not used by the spike) | MIT, iTerm2-Color-Schemes | `Sources/GhosttyTheme/LICENSE` |
| DisplayLink 3.0.1 | MIT | GitHub license API |
| Statically linked into `libghostty.a` (symbols present: `FT_Init_FreeType`, `onig_new`, `png_create_read_struct`, simdutf, highway, wuffs, zlib inflate/deflate) | FreeType (FTL/GPLv2 dual; use FTL with credit), Oniguruma (BSD-2), libpng (libpng license), zlib, simdutf (Apache-2.0/MIT), Highway (Apache-2.0/BSD-3), wuffs (Apache-2.0/MIT), uucode | Symbol scan. **The wrapper's notices do not cover these**; its README says so. Verify each license against `pkg/` at the pinned commit. |
| Embedded fonts in `libghostty.a` | "Symbols Nerd Font 3.4.0" plus OFL font data (strings include an OFL "Kawkab Mono" name table; JetBrains Mono expected as Ghostty's default font) | String scan. Needs an exact font inventory with OFL/MIT notices. |

## Recommendation and next steps

1. **Adopt** libghostty-spm `.exec` behind `TerminalAdapter` in the app's terminal module, pinned to the same exact tag and checksum. Keep the binary and product import confined to that module.
2. **Port `SessionReaper`** into the adapter's `terminate()`. Add a "running jobs" close confirmation.
3. **Run the manual checklist** below on this spike (`swift run GhosttySpike`), then once more inside the signed, hardened-runtime development build (PLAN §8.1).
4. **Bump policy:** review the wrapper diff and `source.patch`, verify the checksum, run `--selftest`, and record the result in this ADR's history. Before the first public release, rebuild the XCFramework from source ourselves (or fork the wrapper) and produce the SBOM and notices for F-licenses, including fonts and static libs.
5. Track upstream libghostty's public API work. When a documented, stable libghostty with a renderer or surface lands, re-evaluate dropping the wrapper.

## Manual test checklist (needs a human)

Run `cd Spikes/GhosttyTerminal && swift run GhosttySpike [--cwd DIR] [--command CMD]`.

1. Type normally: fast typing, key repeat, Option and dead keys (´ e → é), Cmd shortcuts are not swallowed, Tab completion.
2. IME: Japanese (Kotoeri) and Pinyin composition; marked text appears inline at the cursor; candidate window sits at the cursor; commit and cancel work; Fn/Globe emoji picker.
3. Mouse: click-drag selection, double-click word, triple-click line, Cmd-C/Cmd-V, right-click menu, scroll wheel and trackpad smooth scroll, scrollback through 10k lines.
4. Mouse reporting in a TUI (`vim` with `:set mouse=a`, `htop`) and cursor shapes.
5. Paste protection: paste multi-line text containing `\n` / `sudo`; bracketed paste in zsh.
6. OSC 52: `printf '\e]52;c;%s\a' $(printf hi | base64)` should be denied silently with no delegate, and prompt once a delegate is wired. Run an OSC 52 read attempt.
7. Links: Cmd-hover and Cmd-click on a URL and on an OSC 8 hyperlink (Claude Code emits these); verify the host policy hook.
8. Interactive agents: run `claude` and `codex` in the pane. Check their full TUI, resize during streaming output, Ctrl-C interrupt, permission prompts, and that file writes land in the project.
9. Ctrl-C/D/Z interactively; `fg`/`bg`; close the window with `vim` open, then with `sleep 500 &` running (confirm the reaper; no ps leftovers).
10. Focus: switch windows and apps, check cursor blink/hollow cursor; Cmd-H/minimize, then restore (render resumes).
11. Light/dark appearance switch, Retina ↔ non-Retina display move, full screen.
12. Fonts: user-chosen font via config, ligatures, emoji width, CJK double-width alignment.
13. Throughput: `yes | head -n 2000000`, `cat` a large log; UI stays responsive.
14. Signed + hardened-runtime build: shell still spawns through `/usr/bin/login`, with no entitlement problems.

## Reproduce

```sh
cd Spikes/GhosttyTerminal
swift build                                   # downloads the pinned XCFramework into .build/artifacts
./.build/debug/GhosttySpike --selftest --out "$PWD/results" --iterations 20   # opens and closes windows briefly; exit 0 = all pass
swift run GhosttySpike                         # interactive window for the manual checklist
```

## TerminalAdapter sketch (app side)

```swift
import AppKit

public struct TerminalLaunch: Sendable, Hashable {
    public var workingDirectory: URL
    public var command: [String]?                // nil = user's login shell
    public var environment: [String: String]     // e.g. STARSLASH_PANE=<uuid>; never secrets
    public var profileID: String?                // agent launcher profile (claude/codex/gemini)
}

public enum TerminalEvent: Sendable {
    case titleChanged(String)
    case workingDirectoryChanged(URL)            // OSC 7
    case gridResized(columns: Int, rows: Int)
    case commandFinished(exitCode: Int?, duration: Duration)   // OSC 133
    case bell
    case openURLRequested(URL, isHyperlink: Bool)              // host applies scheme allow-list
    case clipboardRequest(TerminalClipboardRequest)            // OSC 52 / paste protection → host decides
    case processExited(alive: Bool)
}

@MainActor
public protocol TerminalAdapter: AnyObject {
    var view: NSView { get }                     // the embeddable surface
    var events: AsyncStream<TerminalEvent> { get }
    var foregroundProcessID: pid_t? { get }      // tcgetpgrp
    var ttyPath: String? { get }

    func start(_ launch: TerminalLaunch) throws
    func paste(_ text: String, protected: Bool)  // text path (bracketed paste aware)
    func sendKey(_ key: TerminalKeyChord)        // key path (Ctrl-C etc.)
    func sendInterrupt()                         // ^C to the fg pgrp
    func performAction(_ action: String) -> Bool // Ghostty binding actions (search, copy, font size)
    func setVisible(_ visible: Bool)             // hidden tabs stop rendering, keep scrollback
    func apply(_ appearance: TerminalAppearance) // supported theme/options subset

    var needsCloseConfirmation: Bool { get }     // running jobs?
    /// Frees the surface, then reaps everything that was on the tty
    /// (SIGHUP → grace → SIGKILL, PID-reuse safe). Idempotent.
    func terminate() async
}

public struct TerminalKeyChord: Sendable, Hashable { public var key: String; public var modifiers: UInt32 }
public struct TerminalAppearance: Sendable, Hashable { public var theme: String; public var fontFamily: String?; public var fontSize: Double? }
public struct TerminalClipboardRequest: Sendable { public let kind: String; public let preview: String; public let respond: @Sendable (Bool) -> Void }
```

`GhosttyTerminalAdapter` implements this with `AppTerminalView`, `TerminalController` (one per app) and `TerminalSurfaceOptions(backend: .exec, …)`, mapping the wrapper's delegate protocols onto `events`. Spike code to reuse: `TerminalPane.swift` (wiring and teardown) and `SessionReaper.swift` (reaper).
