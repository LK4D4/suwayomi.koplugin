# Sandbox runbook

Use this for required UI visual validation and opt-in live server or KOReader integration checks. Select the required evidence in [the testing guide](agents/testing.md). Feature scenarios live in [testing recipes](testing-recipes.md).

## Start a fresh sandbox

### Prerequisites

The shipped launcher supports **Linux x86_64**: native Linux, Windows with [WSLg](https://learn.microsoft.com/en-us/windows/wsl/tutorials/gui-apps), a Linux VM with a desktop, or a headless Linux/cloud host with Xvfb. It is not a native Windows or macOS runtime launcher. Docker is not required.

Provide these prerequisites in that Linux environment:

- [Python 3.9+](https://www.python.org/downloads/). The Python tooling uses only the standard library; no pip packages are required.
- A working graphical session (or `xvfb-run` from the `xvfb` package on headless Linux/cloud machines) and the system dependencies needed by the pinned [KOReader desktop Linux](https://github.com/koreader/koreader/wiki/Installation-on-desktop-Linux) release. KOReader v2026.07.1 uses SDL3 and bundles its SDL3 shared library; the sandbox does not require a separate SDL2 installation. A bare shell without a display or `Xvfb` cannot start KOReader. Install `xdotool` optionally if you need pagination or native reader input. Use the distribution's documented dependencies when provisioning the environment, and inspect the sandbox's private `logs/reader.log` for missing libraries or display initialization failures.
- HTTPS access for setup to fetch the pinned [KOReader releases](https://github.com/koreader/koreader/releases) and [Suwayomi releases](https://github.com/Suwayomi/Suwayomi-Server/releases). See [Suwayomi installation guidance](https://github.com/Suwayomi/Suwayomi-Server#downloading-and-running-the-app) for upstream requirements.

[scripts/sandbox.py](../scripts/sandbox.py) owns the release pins and download selection; `sandbox.json` records the installed versions. The scripts download application releases but do not install OS packages or change firewall, routing, DNS, or other network configuration. Provision missing prerequisites separately.

On Windows, run `wsl.exe -- bash`, then run the commands below from the plugin checkout inside Linux. Both `SOURCE` and `ROOT` must be Linux paths, and both services must run in that same environment. Windows paths and a successful Windows browser request do not establish connectivity from KOReader.

### Setup and deploy

Run these commands from the candidate plugin root. Choose an absolute, disposable `ROOT` outside the checkout. Use the same exported values in each terminal or supervised process:

```sh
export SOURCE="$PWD"
export ROOT="$HOME/suwayomi-sandboxes/chapter-check"
python3 scripts/sandbox.py --root "$ROOT" setup
python3 scripts/sandbox.py --root "$ROOT" deploy --source "$SOURCE" --revision "sandbox-candidate"
```

`setup` requires an absent or empty root. It refuses existing contents; there is no destructive reset. For another clean comparison, choose a new root. To select unused ports, add `--server-port 4569 --inspector-port 8083` to `setup` with your chosen values. An occupied service port is an error, not permission to kill an unrelated process.

Authentication is explicit. `setup --auth-mode basic_auth` is the default; use `setup --auth-mode simple_login` or `setup --auth-mode ui_login` in a different empty root for either login method. `sandbox.json` records `auth_mode`, and setup writes the matching server and plugin settings. Roots created before this field existed remain Basic Auth. The launcher does not switch or fall back between modes.

Setup creates isolated runtime trees, server data, a KOReader profile, and client downloads. It generates `server-data/local/Sandbox Alpha/Chapter 001.cbz` through `Chapter 003.cbz`, each containing three visibly labeled PNG pages. No personal server, settings, credentials, or library copy is needed.

Deployment copies only the canonical runtime payload into `profile/plugins/suwayomi.koplugin`. `deployment.json` records the caller-supplied revision label and SHA-256 for every deployed file. The script does not authenticate the label against Git; record dirty changes separately and compare the manifest with the intended candidate when reporting exact-hash coverage. The copy does not follow later source edits. Stop KOReader before redeploying. Deployment refuses changed or unrecorded files in an existing payload rather than overwriting uncertain data.

Deployment also refreshes the sandbox-only inspector patch and records its digest. Stop the reader and redeploy after changing the tooling; this leaves credentials and downloaded fixtures intact.

### HTTPS coverage

Use HTTPS when changing transport or authentication. HTTP-only smoke checks do not exercise KOReader's LuaSec client. Install `openssl` and `socat` in the Linux environment, then add `--https-port 4570` to `setup` in a fresh root. The HTTPS, backend, and inspector ports must differ.

Setup generates a private, 30-day localhost certificate under `tls/` and sets the plugin and setup wizard to the HTTPS endpoint. No system trust store is changed. The Python readiness client trusts only this root's certificate; KOReader retains its existing LuaSec certificate policy. This checks HTTPS transport compatibility, not production certificate validation. Create a fresh root after certificate expiry.

Start `run server` and wait for `server ready`, then start this command in another supervised process:

```sh
python3 scripts/sandbox.py --root "$ROOT" run tls
```

Wait for **`tls ready`** before starting the reader. This requires certificate-verified HTTPS, authenticated API access, and HTTP 401 without credentials. The TLS proxy and HTTP backend bind only to loopback. Socat's `verify=0` means clients need no client certificate; it does not disable the readiness client's server-certificate validation.

Run `auth-smoke` and the normal UI checks against the configured HTTPS endpoint. Authentication modes remain separate fresh-root controls. Stop the reader, then `stop tls`, then the server; `status` must show all three stopped. Keep TLS keys and raw proxy logs private with the rest of the sandbox.

### Run and wait for readiness

Keep each command in a separate terminal or harness-supervised foreground process. Start the server first:

```sh
python3 scripts/sandbox.py --root "$ROOT" run server
```

Wait for **`server ready`**. This requires authenticated API seeding of the Local source library and rejection of a separate unauthenticated request, not just process creation. The launcher's Basic, Simple, or UI Login session stays in memory and independent of KOReader. No cookie or token is shared with the plugin, so readiness does not prove plugin authentication. See [authentication](authentication.md) when testing its protocol. In the second terminal, start KOReader:

```sh
python3 scripts/sandbox.py --root "$ROOT" run reader
```

Wait for **`reader ready`**, which requires authenticated inspector access. In a third terminal, inspect owned-process state:

```sh
python3 scripts/sandbox.py --root "$ROOT" status
```

If SDL display selection is necessary, prefix the reader command with `SDL_VIDEODRIVER=x11` or `SDL_VIDEODRIVER=wayland`, only when that driver and display are available. Keep the existing `DISPLAY` or `WAYLAND_DISPLAY` from the graphical session. The launcher does not create a desktop or display server.

On headless Linux or cloud machines without a desktop session, launch the reader under `xvfb-run`:

```sh
xvfb-run -a -s "-screen 0 1280x1024x24" python3 scripts/sandbox.py --root "$ROOT" run reader
```

When sending input with `xdotool` to an `xvfb-run` reader, read both `DISPLAY` and `XAUTHORITY` from the reader process's `/proc/<pid>/environ` matched by `KO_HOME`.

`run reader` does not require `run server`. For UI-only visual validation of synthetic states that a fresh local Suwayomi-Server does not expose (such as multiple extension updates, obsolete/NSFW entries, or multi-language pickers), you can run a disposable loopback mock GraphQL server outside the checkout on `127.0.0.1:<server_port>` enforcing the Basic Auth credentials from `secrets.json`, then run the reader under `xvfb-run`, capture and inspect `ui screenshot` PNGs, and stop both processes when done. Record mock-server runs as UI rendering evidence, not live server compatibility.

`status` reports running/stopped state, not readiness. A spawned PID, open TCP port, or HTTP acknowledgment alone is not readiness or a successful plugin request. Report startup failure directly. `stop` targets only sandbox-owned services; never stop another application to free a port.

If a port is reported busy, inspect it with `ss -ltn` and check the sandbox's owned-service status. Stop only services owned by this sandbox; choose another fresh root and ports when another process owns the listener.

### Observe and run the single-chapter smoke

From the plugin root, with both services ready and the fresh English-language profile:

```sh
python3 scripts/sandbox.py --root "$ROOT" ui home
python3 scripts/sandbox.py --root "$ROOT" ui observe
python3 scripts/sandbox.py --root "$ROOT" ui tap "Library"
python3 scripts/sandbox.py --root "$ROOT" ui wait "Suwayomi Library"
python3 scripts/sandbox.py --root "$ROOT" ui screenshot "$ROOT/evidence/library.png"
python3 scripts/sandbox.py --root "$ROOT" smoke
```

Use returned labels and titles for further navigation. Smoke follows Library, Sandbox Alpha, Open chapters, and a not-yet-downloaded fixture chapter. It invokes Download, waits for Downloaded, checks exactly one new CBZ and unchanged existing archives, and compares all three PNG pages with the source fixture. It then opens that archive, captures a screenshot, and uses the reader menu's Go to Suwayomi action to return. Inspect the returned evidence and screenshot; invocation alone is not success. This does not cover bulk limits, retention, auth failures, or hardware behavior.

If a bundled fixture chapter remains open after manual checks, close it with:

```sh
python3 scripts/sandbox.py --root "$ROOT" ui close-reader
```

Then shut down the sandbox:

```sh
python3 scripts/sandbox.py --root "$ROOT" stop reader
python3 scripts/sandbox.py --root "$ROOT" stop server
python3 scripts/sandbox.py --root "$ROOT" status
```

`ui close-reader` is a reader transition, not process shutdown. By default it expects the bundled `Chapter 001`–`003` list. For custom fixtures, pass `--title "Expected chapter screen title"`; the helper still uses the normal **Go to Suwayomi** action and requires that exact destination without an open document. Close custom documents before `stop reader`, whose automatic close uses the default fixture check. Keep a failed sandbox for diagnosis; starting fresh does not require deleting it.

### Exercise authentication through the actual setup UI

Choose a fresh root with the authentication mode under test, deploy the candidate, and start both services as above. For UI Login, use `setup --auth-mode ui_login`. Then run:

```sh
python3 scripts/sandbox.py --root "$ROOT" auth-smoke
```

This English-profile scenario opens **Settings > Setup wizard**, fills all three visible inputs from the sandbox's private configuration, and visits all three authentication choices before selecting the configured method. It tests a deliberately wrong password, requires the failed setup title and disabled **Continue**, restores the correct password, and requires the real worker's success message and tested title with **Continue** enabled. It dismisses result messages through ordinary widget handlers, continues setup, selects the existing sandbox download directory with **Use this folder > Choose**, and runs the single-chapter smoke above. It saves credentials through the real setup callback, not by editing plugin settings. Run it once per fresh comparison root; like `smoke`, it needs an unused fixture chapter.

For deliberate failed credentials or individual controls, use the observed field hint or its 1-based index:

```sh
python3 scripts/sandbox.py --root "$ROOT" ui home
python3 scripts/sandbox.py --root "$ROOT" ui tap "Settings"
python3 scripts/sandbox.py --root "$ROOT" ui tap "Setup wizard"
python3 scripts/sandbox.py --root "$ROOT" ui fill "Server URL" --credential server_url
python3 scripts/sandbox.py --root "$ROOT" ui fill "Username" --credential username
python3 scripts/sandbox.py --root "$ROOT" ui fill "Password" --credential password --invalid
python3 scripts/sandbox.py --root "$ROOT" ui tap "Test connection"
python3 scripts/sandbox.py --root "$ROOT" ui observe
```

Wait for the final failure message, not the loading message. `ui tap "Dismiss message"` dismisses an ordinary informational popup; it does not dismiss a loading operation. Require the failed setup title and disabled **Continue**. Restore the password with `ui fill "Password" --credential password`, test again, dismiss the success message, and require the tested title before continuing. To change methods, tap the observed **Authentication: Basic Auth**, **Authentication: Simple Login**, or **Authentication: UI Login** button, then the desired method in **Authentication method**. Existing typed fields stay in the connection dialog.

For saved-credential controls, open **Settings > Connection > Login information**, fill the visible fields, choose the method, and tap **Save**. Dismiss its saved message, then use the existing **Test connection** action. Correcting settings does not retry failed downloads: navigate to the failed chapter and invoke its ordinary **Retry** action explicitly. Use `ui observe` between steps rather than assuming a previous dialog remains current.

`ui fill FIELD --stdin` accepts exact text from standard input for other visible single-line inputs, including numeric settings. Supply sensitive text through a private pipe or a Python caller, not command arguments or shell history; a trailing newline is rejected. Do not capture screenshots while any password is revealed. Field observations and fill results omit all input values. Screenshots are raw framebuffer evidence and can still contain visible usernames, endpoints, or revealed passwords.

`auth-smoke` does not establish restart, session expiry, independent concurrent sessions, concurrent download limits, read sync, credential changes during active work, ambiguous mutation failures, or bounded authentication recovery. Exercise those separately using the plugin's ordinary widgets and owned-service `stop`/`run` controls. Launcher sessions are intentionally independent of plugin sessions, so successful seeding cannot establish those contracts.

For a server-restart control, keep the plugin process alive while using `stop server` followed by `run server`, wait for authenticated readiness, then exercise another protected operation. Restart probes tolerate TIME_WAIT sockets but still refuse live listeners. A new plugin process alone cannot prove recovery of an existing cookie. For idle-session behavior without a 30-minute wait, a disposable transport control may send an invalid cookie to the real server; record that as injected session invalidation, not elapsed-time expiry.

For UI Login, a normal server restart can preserve JWT validity. Test access rejection and refresh-token rejection separately, including a refresh timeout/server error that must not trigger login fallback. Use short configured token lifetimes for elapsed-time expiry, or label injected invalid-token controls explicitly. Neither control establishes the other.

## Inspect the UI safely

The repository ships [sandbox_ui.py](../scripts/sandbox_ui.py) and [sandbox-inspector.lua](../scripts/sandbox-inspector.lua); machine-local inspector prototypes are no longer prerequisites. Setup installs the patch only into the sandbox profile as `patches/2-sandbox-inspector.lua`. It uses KOReader's bundled HTTP inspector, not a production plugin modification or a separate execution service.

The inspector binds to `127.0.0.1` and requires the private `profile/inspector.token`; its port comes from `profile/inspector.port`. Server credentials live in `secrets.json`. Helpers read these files internally. Do not pass secrets as command arguments, print them, or enable transport logging that records headers. Keep the root private and never expose the inspector to a LAN or the Internet. Verify rejected missing/wrong tokens when changing this boundary.

Prefer `observe` for titles, labels, enabled controls, field hints/indices, and page state. `tap` resolves a unique enabled label, waits for its first paint, then queues the existing widget handler on KOReader's next UI tick. `fill` sends a bounded, authenticated POST only to an observed editable input; it uses the widget's ordinary delete/insert methods and waits for the edit acknowledgment without exposing text. The inspector recognizes a dialog's own virtual keyboard, but never skips unrelated modal windows. Missing, stale, or ambiguous controls are failures. Re-observe after navigation or asynchronous updates. `wait` has a deadline and reports the last observation on failure; a matching title does not establish download completion. Use framebuffer screenshots for layout, clipping, covers, rendered pages, and unexpected dialogs, not after every tap. An empty or unsupported observation needs investigation, not a passing assertion.

The inspector also discovers button layouts nested in visual containers, including ordinary confirmation dialogs and touch-only KOReader's button tables without a D-pad focus layout. Re-observe the confirmation and activate its exact visible label; do not bypass confirmation callbacks or traverse arbitrary object properties.

Reader transitions can briefly interrupt inspector access. The helper bounds connection-refused retries to a 15-second transition deadline. It also retries connection resets for read-only observations during that interval, but never replays a possibly executed control action. Other network errors are failures.

The inspector's Bearer token is unrelated to Suwayomi authentication and remains mandatory in all server modes. The allowlist does not expose arbitrary Lua evaluation, global-object browsing, settings assignment, or generic method invocation. When changing input controls, verify rejected missing/wrong tokens, stale fields, unsupported routes/methods, and oversized bodies as well as a real dialog edit. These instructions describe required checks, not checks already executed.

### Native reader controls and incomplete observations

The inspector does not expose every widget. Native configuration choices can have empty labels. If a visible control is still missing after re-observation, capture the framebuffer and use the actual visible control through desktop input. Nested confirmation buttons are now observed directly, so try their labels first. Do not bypass confirmation by calling the downloader, or widen the inspector's method allowlist.

For an X11/WSLg session, `xdotool` is an optional input tool. Identify the window by a process whose `/proc/<pid>/environ` contains the exact sandbox `KO_HOME`; matching only the title can select another KOReader session. Send keys to that window, and derive click coordinates from a current screenshot rather than reusing another dialog's coordinates. On the pinned desktop reader, **Return** opens the bottom configuration panel, **Escape** dismisses it, and **Right** advances the reader. Wait for reader initialization after opening, then verify the page change independently.

The generated three-page CBZ can fit entirely on one screen in the default cropped continuous view. Advancing can then show the end-of-document dialog while the reported top page and saved progress remain **1/3**, not 100%. That is not a valid final-page-only control.

For a final-page test:

1. Open the bottom configuration panel and select **View Mode: page** under the page-view icon. Use a screenshot if the choices have empty observed labels.
2. Advance through native input until observation reports `document_page == document_pages`; also inspect the rendered last-page label.
3. Leave the document unfinished and close through **Go to Suwayomi**. Check saved `percent_finished == 1`, non-completed status, plugin/server unread state, and archive presence.
4. For the positive control, reopen and use the native **Mark as finished** action. Check archive protection while open and the configured outcome after close. A completed document can remain downloaded when retention is Off.

Read synchronization is asynchronous. A pending local read entry immediately after close is not a failed server update; wait for the server result and cleared pending state within a bounded deadline.

## Upgrade workflows

Use [upgrade acceptance](upgrade-acceptance.md) for repeatable synthetic upgrade states, fail-closed assertions, and the separate Palma release-readiness gate. Ordinary smoke and unit checks do not replace those controls.
