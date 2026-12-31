# Powerline user guide

[Powerline home](../README.md) · [Install and run](../README.md#install) · [Source and tests](#building-and-testing)

## Contents

- [Navigation and shortcuts](#finding-a-reading) · [Battery menu](#replace-the-battery-menu) · [Launch at login](#launch-at-login) · [Software updates](#software-updates)
- [Interpreting readings](#reading-the-numbers) · [Temperature](#temperature) · [Fan speed](#fan-speed) · [Charging example](#charging-example)
- [Processors](#processors) · [Stopping apps and processes](#stopping-apps-and-processes) · [System memory](#memory) · [GPU memory](#gpu-memory)
- [Local models](#local-models) · [Live inference](#live-inference) · [Model history](#model-history) · [GPU wired memory](#gpu-wired-memory) · [Model size estimates](#local-model-estimate)
- [Recordings](#recordings) · [Recorded models](#local-models-in-recordings) · [Inference during playback](#inference-during-playback)
- [Storage and privacy](#storage-and-privacy) · [References and implementation](#references-and-implementation)

## Finding a reading

| Shortcut | View | What to look for |
| --- | --- | --- |
| ⌘1 | Overview | Follow the colored paths from the power source to the battery and Mac. Click the cooling row or GPU Memory meters to compare the last 15 minutes. |
| ⌘2 | Battery | Compare the adapter connection limit with input, charge current, voltage, capacity, cycle count and thermal state. |
| ⌘3 | App Usage | Click a column to sort, search by name or PID, and select a row to see processes. All Processes includes readable background work. Right-click an app or a process to stop it. |
| ⌘4 | History | Compare power, temperature, fan speeds, memory pressure, GPU memory, model sessions and battery level. Choose CPU, GPU or Battery, then move over either cooling graph to inspect one sample across both graphs. |
| ⌘5 | Memory | Review memory use, model estimates and the GPU wired limit. The chart button opens the past hour in History. |
| ⌘6 | Local Models | See loaded instances, live inference, streaming rates and GPU figures. Click the chart next to a model to inspect its history. |
| ⌘7 | Processors | Compare recent activity across CPU cores, GPU components and Neural Engine memory links. |
| ⌘8 | Recordings | Play a session, inspect local models at the playhead, or watch the current recording. |
| ⇧⌘R | Start or stop recording | Capture this Mac’s sensor readings from any panel. |
| ⇧⌘E | Export | Save a QuickTime movie from a recording, or CSV readings from the other panels. |
| ⌘R | Refresh | Read the latest values available from macOS. |
| ⇧⌘P | Pause or resume | Stop polling temporarily. Resuming starts a new segment. |
| ⌘, | Settings | Configure startup, sampling, temperature units, animation and the menu bar. |

Closing the window leaves monitoring running. Choose **Open Powerline** from the summary to return to the full app, or press ⌘0 when Powerline is active. Quit with ⌘Q to stop monitoring.

### Replace the Battery menu

[View the combined menu](BatteryMenu.png) · [View the settings](LaunchAtLogin.png) · [Side by side](MenuBarReadings.png) · [Stacked](MenuBarStacked.png) · [Vertical battery](MenuBarVertical.png)

In **Powerline → Settings → Menu Bar**, turn on **Replace the macOS Battery menu**. Powerline reuses its single summary item and hides Apple’s Battery item while it runs.

Under **Show**, choose **Percentage and power draw (stacked)** to put the battery percentage above the Mac’s power draw. Turn on **Vertical battery icon** below the picker to save more space without shrinking the readings. Powerline remembers this choice when you switch layouts.

**Battery percentage and power draw** keeps both on one line. Choose **Battery percentage** or **Mac power draw** for a single reading.

The watts show the Mac’s current system load, excluding power going into the battery. If only one reading is available, Powerline shows that reading. The same choices work with the standalone Powerline menu.

- **Open Powerline** opens the dashboard with the Dock icon, menu commands and all eight panels. You can also reopen the running app from Finder to show the dashboard. The gear opens Powerline Settings. When the last window closes, the combined menu keeps monitoring without a Dock icon. Subsequent launches start in the menu bar while replacement is on.
- The summary shows battery charge, estimated time, power source, capacity, cycles, adapter rating and power flow. **Battery Settings…** opens macOS settings.
- **Energy Mode** offers Automatic, Low Power and, on supported Macs, High Power. Approving the macOS administrator prompt changes only the selected power source. Powerline checks the source and mode before writing and verifies the result. No password is stored.
- **Top Apps by Power** shows the three highest recent app power estimates. A bolt marks apps estimated to be using at least 1 W in the latest sampling interval. This is Powerline’s threshold. Apple’s [Battery status menu](https://support.apple.com/guide/mac-help/mchl173fcc57/mac) can show different apps and additional system-only controls. Click a row for the app’s processes or the arrow to see all apps.
- Turning off replacement restores both your previous Powerline display preference and the native Battery preference. A normal quit restores the native item until the next Powerline launch. If you manually re-enable Battery in **System Settings → Menu Bar**, Powerline withdraws its own item and disables replacement.
- Replacement uses the current user’s per-Mac Control Center Battery preference. Apple does not document its format. Powerline recognizes the default and the tested visible and hidden values on macOS 26–27. If macOS blocks the change or the format is unknown, Powerline leaves replacement off. After a force quit, reopen Powerline or restore Battery in **System Settings → Menu Bar**.

With replacement off, **Show a separate Powerline menu** controls the standalone summary. Upgrading from 2.8 keeps existing Battery replacement choices. The retired Dock preference never enables replacement by itself.

### Launch at login

**Powerline → Settings → Startup → Launch at login** works independently of Battery replacement. Leave it off to launch Powerline manually. Switching it on uses [Apple’s login-item service](https://developer.apple.com/documentation/servicemanagement/smappservice/mainapp). If macOS requests approval, click **Open Login Items…** to allow Powerline.

## Software updates

Powerline 2.10.0 introduces in-app updates. If you have an earlier version, quit it and [install the latest release](https://github.com/mweingartner/powerline/releases/latest) in Applications once. Eject the disk image and open the installed copy.

- **Check now** from **Powerline → Check for Updates…**, the download arrow in the menu bar summary or **Settings → Software Update**.
- **Review a release** in the update window. You can install it, skip that version or ask for a reminder. The app verifies the download, installs it and relaunches. If a macOS permission prompt appears, review the app and destination before approving it.
- **Install automatically** by enabling **Download and install updates in the background** in **Settings → Software Update**. This requires automatic checks. Powerline downloads eligible updates, verifies them and restarts itself, including when running in the menu bar. Some updates may still need authorization.
- **Keep recording or exporting** without interruption. Powerline defers scheduled checks and new automatic downloads during session work. A download already in progress may finish. Installation waits for the final recording sample and any movie export to finish. If you turn off background installation while an update is staged, the prepared update can still install on your next normal quit.
- **Turn off daily checks** in **Settings → Software Update**. Manual checks remain available. If the Mac is offline or verification fails, leave the installed copy in place and try again later.

Powerline uses [Sparkle](https://sparkle-project.org/) to check the signed feed on the latest stable GitHub release. Sparkle validates the feed for Powerline and verifies the disk image signature before extracting the app. Daily checks are on by default. Automatic installation is off by default.

## Reading the numbers

* The charge percentage and time estimates come from the operating system. A battery cycle counts cumulative usage equivalent to one full discharge. Maximum capacity uses Apple's health percentage from System Information when available. The fallback uses full charge divided by design capacity, capped at 100%. Raw charge in mAh can differ from the percentage shown by macOS.
* Input is the power entering the Mac. The connection limit is the wattage macOS reports for this connection. It can differ from the wattage in the adapter name. Wall draw and conversion loss use the ratio of wall energy to system input energy over the same interval, applied to input watts. Inconsistent counters produce a dash. Battery watts and amps in Battery, History and CSV are signed, with positive values for charging. The flow diagram uses magnitudes and arrows. Sensor values can refresh at different rates and may include conversion losses. Powerline displays the controller's update time where available.
* A dash means a reading is unavailable. The ≈ symbol marks calculated power or capacity. Where possible, missing battery power is estimated from voltage and current, or another missing power value is calculated from input, battery and load. Model-specific fields such as temperature and adapter efficiency can be absent.
* An app's estimated power is the change in readable Darwin process energy counters, in nanojoules, divided by elapsed seconds and by a billion. These counters largely reflect CPU work. Screen, GPU, radio and shared services can consume power outside the app figures. The sum of the rows need not equal the Mac's draw. New processes need two samples. Inaccessible and unsupported counters stay blank in CSV. An asterisk means partial coverage within a known group.
* Grouping uses the running app and bundle path. Embedded helpers are combined where identifiable. A shared or independently installed service can appear separately. A short-lived process may finish between samples. Energy accumulates in memory for the time a group is observed during this run. CPU is expressed per core. Memory is physical footprint.
* History integrates observed Mac power over time using the trapezoidal rule. It omits gaps between sessions, pauses, sleep and missing readings. A chart covers the available samples within the selected period. Long charts retain highs and lows at reduced resolution.

## Recordings

Choose **Start Recording** in the toolbar or press **⇧⌘R**. Powerline samples about once per second while the Mac is awake. The recording continues when switching panels or closing the window. The red stop control ends the session and opens it for playback. **⌘8** returns to Recordings. The back button opens the saved sessions list. Use the ••• menu or right-click a saved session to rename it or move it to the Trash. Deleting a session leaves exported movies alone.

[Session player](Recordings.png) · [Highs and lows](SessionExtremes.png) · [Example QuickTime movie](Powerline-session.mov)

- **Review a session.** The summary shows ranges, the fastest fan, estimated energy use and battery level at the start and end. Select **Highs & Lows** to compare the extremes of each CPU core and fan, GPU renderer and tiler, Neural Engine memory traffic, temperatures, memory, power and charge. Select any available reading to jump to its first occurrence.
- **Play and scrub.** Press Space to play or pause and the arrow keys to step by one measurement. Drag the slider or the graphs, jump to either end or change playback speed from 0.5× to 30×. The screen shows the last minute during recording and the entire timeline in playback. CPU and Neural Engine deltas require two samples. A dash marks missing data. Individual GPU and Neural Engine core occupancy is unavailable. ANE percentages count memory traffic observations above the lowest 2 GB/s band. Memory and charge graphs emphasize changes over their recorded ranges. GPU memory can overlap system memory.
- **Interpret energy.** Battery used is estimated from the discharging portions of the signed battery power curve in watt-hours. Charge gained later does not erase energy used earlier. Mac energy integrates system power. The estimates skip missing readings and gaps. Powerline compresses long interruptions such as sleep, marks breaks and resets counters. Distinct sensors can update more slowly than the sample rate.
- **Export Movie** saves a silent H.264 QuickTime .mov with a 1600 × 900 dashboard at the recorded speed, with a frame for each measurement and extra frames at recorded inference boundaries and speed changes. When the session contains models, the movie adds rows below the dashboard. Clear **Include model names and GPU memory** in the save dialog to omit model rows, inference timing and speed traces. Up to 24 model rows fit in the video. The player shows all of them. No desktop pixels, microphone audio or screen recording permission are involved. The movie includes the session name and Mac chip. Cancel an export to leave the destination unchanged.
- **Storage.** Session folders live in `~/Library/Application Support/Powerline/Recordings`. Each has a metadata file and timestamped sensor readings, including model inventories when enabled. No app or process list is stored. Sessions persist until deleted, independently of the seven-day history. The recorder keeps a one-minute live preview in memory and writes each sample to disk. A normal quit ends and saves the recording. After an unexpected exit, the next launch can recover complete samples. The main monitoring interval stays unchanged. Stop recording before pausing monitoring.

### Local models in recordings

[Player with example model data](RecordedModels.png) · [QuickTime demo with simulated server replies](RecordedModels.mov)

- Leave **Settings → Privacy → Record model history** on to include local AI models. Choose enabled servers in **Local Models**. Each recording saves its own snapshots, so playback works after a server stops or the seven-day history expires. Turning the setting off stops further model capture, including during an active recording. It leaves existing recordings alone. Recordings made before 2.1 have no model data.
- Open **Recordings** and drag across a model graph or scrub the player. Each row follows a separate server and model instance. The readout follows the last sample at or before the playhead. Shading shows when the instance was loaded. The line is scaled to that instance’s peak. A dashed line means the model was loaded and its GPU memory was unknown. Server-reported zero is displayed as zero. **≈** marks a worker footprint, which can include buffers shared with the runtime. An ambiguous worker stays unassigned.
- Expand the model name and click **Loaded**, **Unloaded** or **Peak** to jump to the corresponding frame. **Already loaded** means the model was present in the first sample. **First seen** marks a new observation without a preceding inventory. A lost connection or sleep breaks continuity. Only a successful poll that confirms absence can establish an unload. Checks usually happen once per second. Events between polls can be missed and the times are the first observations.
- Recordings store model names and identifiers, server names, GPU byte counts and measurement sources until the session is deleted. Credentials, prompts, outputs, PIDs and raw server responses are excluded. The session title still appears in a movie with the model option turned off.

### Inference during playback

[Qwen4 playback](RecordedRates.png) · [QuickTime example](RecordedRates.mov) · [Older recording with averages](Inference.png) · [Optional Python helper](../Integration/powerline_metrics.py)

1. Leave **Record model history** and **Include inference timing in recordings** enabled in **Settings → Privacy**. Start a new recording with ⇧⌘R and use Ollama or LM Studio as usual. You can switch panels or close the window. No streaming helper is needed. The model must appear in the inventory of an enabled server.
2. Open **Recordings** (⌘8) and choose a session. Under **Inference**, select a model, then drag across any graph or use the left and right arrow keys to step through readings. The green line shows the rolling speed estimate at the playhead. Click the magnifying glass to zoom all four graphs to one run, or click again to return to the full session. The range under **Output speed** shows the lowest and highest recorded estimates in view. Compare them with GPU utilization, Mac power and GPU temperature on the same clock.
3. Powerline samples about twice per second. **≈** marks an estimate. The [automatic rate calculation](#how-automatic-estimates-work) uses a rolling window of roughly 1–1.6 seconds, so very brief changes can be smoothed out. Green bands show timed requests or observed output. If you stop during a response, the collected readings remain available. Without a completion report, each continuous stretch of output is selectable as a run. Gaps indicate missing estimates. A dash does not establish that the model was idle.
4. Hardware readings cover the entire Mac and may include other work. Powerline uses the latest sample at or before the playhead. Sensor values update independently and a short request can fall between samples. Recordings use the faster SMC system power reading (PSTR) when it has a supported format and a plausible value, falling back to the existing power controller otherwise. Adapter and battery values can update more slowly. Movie export includes a speed graph and rate updates between hardware readings when model rows are included.

**Capture and attribution**

The recorder saves the timestamp on the session clock, the model identifier, the estimated rate and whether the estimate came from a worker or client connection. It discards connection counters, packet metadata and log text. On default ports, the recorder checks up to 64 KiB of recent log text for worker assignments and tracks new timing reports. It ignores past completions. Standard timing reports can include run intervals, sources, output token counts and response averages. Ambiguous results stay unassigned.

The footer shows the completed average when available. Runs with no samples, including older recordings, retain their original average bar if a speed was reported. Client decode averages and compatible llama.cpp evaluation lines use output timing. The estimated Ollama MLX speculative request average divides iterations plus accepted tokens by elapsed request time, including prompt processing. Lines without a timestamp use the time Powerline read them. Previous sessions cannot recover samples retroactively.

**Optional exact client reports**

The bundled Python helper uses only the standard library. Choose **Show Python reporting helper in Finder** under **Settings → Privacy**, or import it from the app resources. Call one matching function immediately after a response, using its final JSON object as a Python dictionary. For live rates, use the [streaming helper](#live-inference) instead. The helper sends numeric metadata, the server name and model identifier through separate private local named pipes for recording and live display. It returns false when there is no active receiver. No conversation content is written to the pipe.

```python
import sys
sys.path.insert(0, "/Applications/Powerline.app/Contents/Resources")
import powerline_metrics

# For an Ollama /api/chat or /api/generate final reply
powerline_metrics.ollama(final_reply)

# For an LM Studio /api/v1/chat result
powerline_metrics.lm_studio(chat_result)
```

[Ollama usage fields](https://docs.ollama.com/api/usage) provide the output count and duration in nanoseconds. [LM Studio chat statistics](https://lmstudio.ai/docs/developer/rest/chat) provide the output count and generation speed. Other instrumented clients can call `report(server, model, tokens, seconds)` using the exact instance name shown in Local Models. The helper can also be used as a transparent filter for newline-delimited JSON or single-line SSE events. Its stdout forwards the original data to your client. Only the metadata goes to Powerline. The app does not modify your server or client configuration.

## Processors

Press **⌘7** or select **Processors** in the sidebar. Choose **1 min**, **5 min** or **15 min**. Move the pointer across any graph to compare all readings at the same time. Move off the graphs to return to the latest readings. Every graph uses a fixed 0–100% scale. A dash indicates a missing reading. A break in a line can indicate sleep, a pause or a sensor that stopped reporting. [See the panel](Processors.png)

* **CPU** shows the average busy time across reporting logical processors. Each tile gives one core’s busy time. Blue shows user and nice time, orange shows system time, and the unfilled area shows idle time. The first sample establishes a baseline. Unlike App Usage, the overall figure is normalized to the Mac’s CPU capacity. It describes time spent busy and makes no adjustment for clock speed or differences in core performance.
* **Core groups** use the performance-level names and counts reported by macOS. Powerline checks these against the device tree before labeling Efficiency, Performance or Super cores. Core 1 represents logical CPU 0. Hyper-threaded processors can show multiple logical CPUs per physical core. Unidentified groups stay together in numerical order.
* **GPU** shows device-wide activity, renderer activity and tiler activity where available. These counters overlap. The core count describes the hardware. This driver does not expose separate utilization percentages for each GPU core.
* **Neural Engine** shows the Core ML core count on supported Macs. The three graphs show the fraction of recorded memory samples above the lowest bandwidth band, labeled 2 GB/s. Powerline counts observations across links for combined traffic, reads and writes separately. Combined traffic uses its own histogram. A value of 0% means all observed traffic stayed in the lowest band. The Neural Engine can still be working. This metric cannot determine the percentage of cores busy, identify a model or count inferences.
* **Sampling and export.** Powerline takes extra processor readings about once per second while the panel is open. The usual monitoring interval applies elsewhere. The panel retains up to 15 minutes in memory during this run. Older power and model archives remain independent. Use **⇧⌘E** here for a CSV with timestamps, segment boundaries, CPU, GPU and Neural Engine readings and one column per logical CPU. Blank fields indicate missing data.

## Stopping apps and processes

Open **App Usage** with **⌘3**. To stop an app and its listed helpers, right-click the app row and choose **Kill App…**. Check the name and process count before confirming. If several instances share a group, this affects all listed instances. To stop a single process, select the app, then right-click its specific PID in the details and choose **Kill Process…**. Standalone background processes also have this action directly in **All Processes**. Searching for a PID can return its entire app group.

**Kill is immediate and can discard unsaved work.** Use the app’s normal Quit command when you need to save first. Cancel leaves the selection running. Powerline checks each process’s start time and uses a task-specific audit token for signal delivery. It skips newly launched helpers and reports permission failures or unverifiable identities. The action uses your account’s permissions. Powerline protects its own process and the system launch process. Some helpers restart automatically. If monitoring is paused, resume it to refresh the list. [Example confirmation for a test app](Kill-confirmation.png)

## Temperature

The Overview row shows the highest valid CPU and GPU sensor readings at each sample and the battery pack temperature. These are internal temperatures. macOS reports thermal pressure separately as Nominal, Fair, Serious or Critical. The History graph shows the current reading, time-weighted average, highest observed value and time of the peak for the chosen sensor. Change the display scale in Settings. Powerline stores and exports temperatures in degrees Celsius.

Temperature history begins with version 1.1. Older power records remain available and have no temperature values. The sampler can miss changes between polls. Each archive interval also saves any intermediate sample that was hotter than both endpoints for a given sensor, with the sample's original time. The most recent unarchived readings stay in memory until the next archive interval.

## Fan speed

Overview shows revolutions per minute (RPM) from the first two fan tachometers. Fan numbers follow the controller’s order. Each ring indicates the fraction of that fan’s reported maximum. Animation follows speed on a slower visual scale and stops at zero or when the reading is unavailable. Powerline suspends rotation while paused, inactive, in Low Power Mode or when Reduce Motion is enabled. You can turn off Animate fans independently in Settings.

History displays all reported fans. The two graphs share a time axis and show values from the same recorded sample under the pointer. Click a fan’s peak to pin both graphs to the first sample at that speed, then switch between CPU, GPU and Battery. Click the peak again or use the close button beside the time to return to live readings. Diamonds mark the latest 100 observed starts per fan. Click the start count for the complete list in the selected period, including time, temperature and speed. A start requires consecutive valid readings of zero followed by a positive speed in a continuous session. A fan can run continuously even when the Mac feels cool. The temperature at the first spinning sample may differ from the temperature that triggered cooling.

Version 1.2 adds fan history and one CSV column per fan. Earlier records and missing readings stay blank. A zero means the sensor reported a stopped fan. Powerline saves both sides of observed speed transitions between stopped and running, along with intermediate speed peaks. Events between polls can go undetected.

## GPU memory

Overview compares three measured values against the current GPU budget. At System Default, the reference is Metal’s recommended working set. Choosing a slider preview has no effect on these meters.

| Reading | Scope |
| --- | --- |
| Model runners | Sum of the resident graphics memory charged by macOS to selected processes. A runner can hold several models, runtime buffers and caches. Some shared or mapped weights may be accounted for elsewhere. |
| GPU in use | The unified-memory GPU driver’s current in-use count across the Mac. This may fall while a loaded model sits idle. |
| GPU allocated | The driver’s system-wide allocation counter, including allocations outside model processes. Allocations can exceed the working set. |

The three readings overlap. Their percentages express size relative to the budget, so they can exceed 100%. No counter here gives an exact per-model share of wired RAM. An idle runner can have a larger resident footprint than the driver’s in-use figure. A dash indicates unavailable data. A zero for model runners means the selected processes have no measured graphics charge, or no processes matched while accounting was available.

Open **Runners** to see process names, PIDs and graphics memory. Powerline recognizes executable names used by Chatter, Ollama, llama.cpp and several other local engines. Automatic detection can miss generic Python hosts or custom binaries. Search by name or PID, then check or uncheck the specific process. Manual choices apply to that process instance until it exits or Powerline quits. Reset to Automatic clears all manual changes. App Usage also has a sortable GPU Mem column and process details. The GPU memory figure can overlap the physical memory column.

Select the meters or the chart button to open GPU Memory in History. Hover for the individual readings, historical budget, power, pressure, RAM and swap. Select Model peak to pin the highest observed runner total in the time range. History retains intermediate peaks and transitions between idle and active runner memory. Runner choices affect future samples only. The power archive and power CSV contain aggregates, never the names of the selected processes. Earlier samples have blank GPU fields. An explicit App Usage CSV includes each group’s graphics footprint in bytes.

## Local Models

Open **Models** in the Overview GPU panel or press **⌘6**. Overview previews two instances and links to the full list. Only reporting servers contribute to the count. “No models loaded” means the server replied with an empty inventory. Offline, disabled, authorization and response errors have separate states. Powerline clears the affected rows when a request fails. **⌘R** checks again immediately. Pausing monitoring freezes both model and process readings.

* [Ollama](https://docs.ollama.com/api/ps) supplies the running inventory at `GET /api/ps` on port 11434. The GPU value comes directly from `size_vram` in bytes. A zero is preserved and a missing value appears as a dash. The total size, quantization, parameter count and context appear separately when available. Server accounting can differ from macOS resident memory.
* [LM Studio](https://lmstudio.ai/docs/developer/rest/list) serves `GET /api/v1/models` on port 1234 when its local server is running. Only entries in `loaded_instances` appear. Two instances of the same model have separate rows. Older servers can use [the v0 list](https://lmstudio.ai/docs/developer/rest/endpoints) with an explicit loaded state. The API’s `size_bytes` is a file size. When one loaded instance and one recognized worker are visible, the row shows that worker’s macOS graphics footprint with its PID. This is a process-level proxy that can include runtime buffers. For multiple workers, use **Choose worker** if you know the PID. Add custom workers first with **Choose Runners**. Each worker can be paired with one instance. The pairing ends when the instance disappears, the process exits, the server disconnects or Powerline quits. Ambiguous memory stays unassigned.
* Chatter is optional and disabled by default. Connect with a session token to read warm Qwen3-TTS profiles from `GET /v1/status` on port 18423. When profiles share an engine, the GPU footprint appears once under **Runner footprints**. Powerline never splits a shared allocation by file size.

Percentages compare the displayed figure with the active GPU budget. Runner footprints are the same process readings used in GPU History and may overlap model rows. Never add the two sets of values. The GPU Memory graph tracks aggregate runner usage independently of the Model History graph.

Use the gear on a server card to disable it, change the local port or enter a session token for LM Studio or Chatter. Changing a port clears the token field. Powerline keeps tokens in memory only and never searches for credentials. Use a read-only token when possible. The app limits requests to fixed paths on `127.0.0.1`, refuses redirects, and skips cookies, response caching and stored credentials. It never starts a server, loads a model, submits prompts or changes runtime settings. While recording model history, checks run at the monitoring interval even with the dashboard closed. An active session checks enabled servers about once per second, retrying offline servers after at least three seconds. With recording disabled, server checks run only in Overview and Local Models. Local Models checks online servers about once a second with Live rates enabled and retries offline servers after five seconds. Elsewhere, outside sessions, offline servers retry after at least 20 seconds. A server that rejects authorization waits for a manual refresh or reconnection.

### Live inference

[Ollama and LM Studio running together](AutomaticRates.png)

Press **⌘6**. Use your existing Ollama or LM Studio client. While Local Models is open, **Live rates** is on by default. You don’t need to start a recording, install a helper, change ports or enable streaming. The model server must already be reporting its inventory to Powerline.

* **Processing prompt** shows input progress when available. **Generating** marks an observed output stream or the final step of Ollama MLX prompt processing. **Loaded** means the model is in memory without a current generation signal. A runtime can be busy without exposing enough information. GPU utilization and memory alone never trigger a badge.
* **≈** marks an estimate. The graph shows recent output speed for that instance. **Last** shows a completed average when the runtime supplies one. A brief peak can differ from the average of the entire request.
* Use **Live rates** to disable this monitor. Switching panels, pausing or closing the window releases the live reader. The panel keeps its own history in memory. Recordings have separate controls in **Settings → Privacy** and continue to capture estimates when you leave this panel. When both are active, the panel reuses the recorder’s readings.

#### How automatic estimates work

Powerline asks the built-in macOS `nettop` utility for numeric loopback counters scoped to local model processes. It samples while supported models are loaded and either the live panel or inference recording is active. It never inspects packet contents, installs a network filter or reroutes requests. It matches a worker to the configured server using both sides of the local connection. The worker takes priority so that the same output is counted once. For some engines the internal stream is observable even if the client waits for a complete reply.

The estimate uses the increase in output packets over roughly 1–1.6 seconds, after two consecutive intervals with output and no new input on the connection. Local workers often flush once per output token. Packet counts and token counts can differ. If only the client connection is available, LM Studio can batch several events per packet. For known chat formats Powerline also checks the number of bytes sent against the approximate size of a text event. These readings are estimates of delivery speed. Batching, special tokens, tool calls and long fragments can skew them. Very short, buffered or entirely in-process generations can have no live rate.

On the default ports Powerline uses local runner timing logs and model identifiers to help match instances. On entry it checks at most the last 64 KiB of each log for runner assignments and recently started work. It doesn’t replay past rates. It leaves unresolved matches blank and drops stale counters on disconnect, unload, input changes or a sampling gap. The app saves no prompt or reply text. If macOS or a runtime changes the available counters, completed measurements can still appear.

#### Optional client counters

Existing integrations with the [Python helper](../Integration/powerline_metrics.py) continue to work. A client that supplies its own token counts takes precedence over automatic estimates. A new client stream should use one `Stream` per request, including the final JSON event, and call `close()` on interruption. Use `advance(number_of_new_tokens)` for a client with its own tokenizer. The private live pipe carries model identity, timing and counter metadata only. The helper sends completed statistics to the recorder separately.

The helper can also process [Ollama streaming events](https://docs.ollama.com/api/streaming) and [LM Studio chat events](https://lmstudio.ai/docs/developer/rest/streaming-events). It counts token records if [Ollama log probabilities](https://docs.ollama.com/api/chat) are already present. Otherwise, it marks text-fragment counts as estimates. In a Python client, feed it each decoded event, including the final response.


```python
import sys
sys.path.insert(0, "/Applications/Powerline.app/Contents/Resources")
from powerline_metrics import Stream

stats = Stream()
try:
    for event in response_events:
        stats.update(event)
        # Handle the event in your client as usual.
finally:
    stats.close()
```

### Model History

Use **Local Models → History** or the chart icon on a model row. In **History**, the panel sits below GPU Memory. Choose a range from 15 minutes to seven days. Each timeline row represents one server, model and instance. Select a row to inspect its GPU readings, hover for the reading at a particular time and select a session to zoom. **Show range** restores the full time period. [Example with test models](Model-history-example.png)

**Compare a model with the Mac’s readings**

* Blue shading marks the time the model was loaded. Read GPU memory in blue and GPU utilization in green on the left. The scales on the right show Mac power in watts, GPU temperature in your preferred units and a shared RPM scale for all fans. Click a sensor card to show or hide its line. Powerline remembers your choices.
* A steady blue line with a low green line suggests an idle model. Bursts of green while the model is loaded can indicate inference. The green line measures the entire GPU from 0 to 100%. Other models, graphics and background work contribute. The graph cannot identify which process generated a burst or detect every job between samples.
* GPU utilization recording begins with 1.8 on Macs that expose the driver counter. Older samples have no utilization data. The archive preserves both peaks and dips between regular writes. When available, power history CSV includes `gpu_utilization_percent`. Use the two-second monitoring interval for short bursts.
* Each card shows the highest reading during the selected model’s visible loaded periods. Peaks can occur at different times. Hover over the graph to see readings at one timestamp. Missing samples leave gaps. Sensor lines work even if a model server reports no GPU memory figure.
* Zoom into a session to compare power before loading with fan activity after unloading. The graph includes 30 seconds to three minutes on each side when available in the selected range. These surrounding readings stay out of the session peaks.
* Mac power matches **This Mac** in the **Power** graph. Choose **Adapter** or **Battery** there to see input or charging power. All sensor readings include other apps and models. A loaded model can be idle, so the graph alone can’t tell how much power one model consumed.
* Overlays use the existing sensor archive, including readings saved before version 1.7. Starting with 1.7, the archive also preserves short Mac power peaks between regular writes.

**Read the timeline**

* **Loaded** (green circle) is the first successful poll that found the model after a successful poll without it. **Unloaded** (orange square) is the first successful poll that found it absent. A new model with the same tag and a different digest gets a separate track.
* **First seen** means the model was already present when monitoring began or resumed. **Last seen** marks the last successful observation if coverage stopped. Sleep, pauses, server errors, reconfiguration, restarts and long polling gaps break continuity. Powerline cannot detect a complete load and unload between checks, or a replacement with the same identity between checks.
* Each step extends the last observed value to the next check that changes it. Solid traces show server-reported GPU bytes and dashed traces show the graphics footprint of a single associated worker. A loaded instance with an unknown footprint still has a timeline. Missing data leaves a gap and a reported zero is drawn at zero. Disk sizes and unassigned shared allocations never supply missing GPU measurements.
* The session list gives observed times and duration. Peaks cover readings within the chosen time window. Sessions that began earlier can show an earlier start time if it is still retained. Select a longer range to see more of the session.
* Recording starts with version 1.6. Earlier power and runner totals remain available. Prior model identities and transitions cannot be recovered from aggregate data.

## Memory

The distribution bar shows physical memory in GiB. Apps estimates anonymous pages excluding purgeable pages. Wired pages stay resident. Compressed counts the physical pages occupied by the compressor. Available estimates free and reclaimable memory, counting speculative pages once. Other is the balance, which can include system allocations. These are approximations and may differ from Activity Monitor. Swap is disk space and is separate from the bar.

The pressure timeline uses macOS’s Normal, Warning and Critical signals. All History graphs share a time range. The memory graphs stay blank before the first 1.3 sample. Move over either memory chart to compare the selected sample with power, temperatures, fan speeds and the GPU budget. Select Used, Available, Wired or Swap for the second graph. History retains pressure transitions and intermediate peaks in used, wired and swap memory. CSV adds the memory fields for periods with memory data. Earlier records have empty fields. A GPU override of 0 denotes System Default.

### GPU wired memory

Powerline shows the current system-wide setting on supported unified-memory Macs. At the default, it displays Metal’s recommended working set as a planning estimate. A model runner can have additional limits. Increasing the ceiling does not allocate RAM. The amount left at full use is simple subtraction from installed RAM and is separate from currently available memory.

Moving the slider adjusts only a preview. Discard resets the preview. To change the system, use Apply Limit, review the proposed value and choose Authorize Change. Use Restore System Default and confirm to remove a custom override. Both actions require macOS administrator authorization. Powerline verifies the setting before and after a change. Custom limits remain in effect after quitting Powerline until changed, restored or the Mac restarts. Powerline installs no startup service and never reapplies a setting.

From a fractional system recommendation, the arrows move to the next whole GiB in the chosen direction. The slider uses whole GiB and leaves at least the larger of 4 GiB and 1/32 of RAM outside its range. The caution threshold is the larger of 16 GiB and one eighth of RAM. The high-risk threshold is the larger of 8 GiB and one sixteenth. These are Powerline warnings. No setting guarantees adequate memory for macOS or other apps. A high limit under load can cause swapping, application termination or an unresponsive system. Save work and unload large models before changing the limit.

### Local model estimate

Enter the total parameter count in billions, weight precision, context tokens and KV cache precision. Expand Architecture & overhead to match the model’s layer count, KV heads and per-head dimension. Use total parameters for mixture-of-experts models loaded in full. The initial 70B example uses 80 layers, 8 KV heads, 128 dimensions per head, 10% weight metadata and 2 GiB of workspace. The metadata and workspace allowances are editable assumptions.

The single-sequence estimate adds raw weights (parameters × bits ÷ 8), full attention cache (2 × layers × KV heads × head dimension × tokens × cache bits ÷ 8), weight metadata and runtime workspace. It compares this total separately against the preview or active GPU budget and estimated available RAM. Cache sharing, sliding windows, hybrid architectures, concurrent requests and runtime allocation strategies can change the result. No model is loaded or downloaded.

## Storage and privacy

Powerline checks enabled model servers over loopback. Software Update uses HTTPS to fetch the release feed and selected downloads from GitHub and its asset hosts. The requests include standard network information such as your IP address and the app version. System profiling is disabled. The updater sends no power readings, app lists, model names or session data. Monitoring changes no charging or sleep settings and needs no privileged helper. An explicit Energy Mode selection uses the built-in pmset command for the selected power source. It runs outside App Sandbox to read process counters and System Information. It keeps the latest 15 minutes at sampling resolution in memory. It writes power, temperature, fan, system memory, GPU utilization and GPU memory readings about every 30 seconds, at segment starts, at observed fan, pressure and GPU limit changes and for intermediate peaks to `~/Library/Application Support/Powerline/History`. The app displays a rolling seven days and removes older daily files as it records. App names, PIDs, file paths and serial numbers are excluded from these files. An explicit App Usage export includes names and PIDs.

**Record model history** in Settings is on by default. The separate `~/Library/Application Support/Powerline/ModelHistory` archive stores timestamps, model and instance identifiers, server names, event types, GPU byte counts and reading sources. It saves observed changes, including short peaks, with checkpoints about every 30 seconds during steady use. It follows the same rolling seven-day window and daily file cleanup as the power archive. No tokens, prompts, responses, process IDs or other model metadata are stored. Model names and instance IDs stay out of the CSV exports. Turning off recording stops new model records and leaves existing history available until it ages out. Pause Monitoring suspends both power and model checks.

## Building and testing

Open `Powerline.xcodeproj` and run the Powerline scheme, or run the commands below on Apple silicon. Use XcodeGen to regenerate the project from `project.yml` after changing the file structure. The [app icon](../Powerline/Powerline.icon) is editable in Icon Composer.

```sh
python3 -B -m unittest discover -s Integration
xcodebuild -scheme Powerline -destination 'platform=macOS,arch=arm64' -derivedDataPath .build/DerivedData test
xcodebuild -scheme Powerline -configuration Release -destination 'platform=macOS,arch=arm64' -derivedDataPath .build/DerivedData build
```

The default scheme uses local ad hoc signing. Tests use a simulated macOS login item, an isolated menu visibility store and simulated Energy Mode authorization, including cancellation, stale values, failed verification and per-source changes. Run the UI tests on a logged-in Mac with Xcode UI testing available. The hardware-independent tests cover charging, full and paused states, mixed power sources, absent sensors, signed conversion, process grouping, counter resets, gaps, chart reduction, local storage and CSV output. Memory tests use simulated administrator actions for apply, restore, denial, stale state and failed verification. UI tests preview and cancel changes. GPU limit changes are disabled during tests. Kill tests start disposable instances of /bin/sleep, verify PID and group scope, exercise cancellation and check actual termination. Model tests exercise partial offload, missing and zero GPU values, multiple loaded instances, worker matching, process ID reuse, legacy replies, authentication, cancellation and load/unload transitions. Automatic inference tests cover connection matching, ambiguous model identities, stream batching, idle requests, client precedence, partial responses, between-frame changes, average fallback, rate gaps, privacy and movie timing. Model history tests cover independent servers, clipped time ranges, short sessions, missing readings, chart reduction, pauses, reconnects and archive replay. Overlay tests check session peaks, hover timing, sensor gaps, stopped fans, unit conversion and zoom. Processor tests cover Mach counter rollover, performance levels, missing samples, memory histogram deltas, synchronized inspection, time ranges and export. Recording tests cover seek positions, extrema, mixed charging and discharge, sleep, archive recovery, one-hour retention, quit, actual sensor capture, movie cancellation and decoded video frames. Model recording tests check timestamps, unload and reload, worker matching, missing coverage, privacy, old files, and video export with and without model rows. UI tests use isolated JSON fixtures and do not query running AI servers.

## References and implementation

* QuickTime export uses [AVAssetWriter](https://developer.apple.com/documentation/avfoundation/avassetwriter) and the asynchronous [pixel buffer receiver](https://developer.apple.com/documentation/avfoundation/avassetwriterinput/pixelbufferreceiver) with the same Core Graphics drawing code as the player.

* The Processors panel combines per-core history and user/system totals inspired by [Activity Monitor](https://support.apple.com/guide/activity-monitor/view-cpu-activity-actmntr43452/mac) and [iStat Menus](https://bjango.com/help/istatmenus6/glossary/). It takes deltas of [Mach processor counters](https://developer.apple.com/documentation/kernel/1502854-host_processor_info) and checks [sysctl performance levels](https://developer.apple.com/documentation/kernel/1387446-sysctlbyname/determining_system_capabilities) against the logical CPU IDs and cluster types in IOKit.
* [Core ML compute devices](https://developer.apple.com/documentation/coreml/mlcomputedevice/allcomputedevices) provide the [Neural Engine core count](https://developer.apple.com/documentation/coreml/mlneuralenginecomputedevice/totalcorecount). Apple’s optional IOReport interface provides the ANE link histograms under `DCS BW`. These counters and group names can change. Powerline checks the channel names, formats and band labels at runtime. A missing or stationary set of counters cannot supply a percentage. The app does not load a model to collect readings.

* [Adopting Liquid Glass](https://developer.apple.com/documentation/technologyoverviews/adopting-liquid-glass), [Designing for macOS](https://developer.apple.com/design/human-interface-guidelines/designing-for-macos) and [App icons](https://developer.apple.com/design/human-interface-guidelines/app-icons) guide the standard sidebar, toolbar, settings and layered icon.
* [IOPowerSources](https://developer.apple.com/documentation/iokit/iopowersources_h) and [adapter details](https://developer.apple.com/documentation/iokit/1523866-iopscopyexternalpoweradapterdeta) supply source data and change notifications. [IORegistryEntryCreateCFProperties](https://developer.apple.com/documentation/iokit/1514310-ioregistryentrycreatecfpropertie) reads optional AppleSmartBattery properties. The driver dictionary and System Information JSON fields can change between models and operating systems.
* [NSWorkspace.runningApplications](https://developer.apple.com/documentation/appkit/nsworkspace/runningapplications), the macOS SDK headers `libproc.h` and `sys/resource.h`, and [XNU resource accounting](https://github.com/apple-oss-distributions/xnu/blob/main/doc/observability/recount.md) inform process sampling. Powerline requests RUSAGE_INFO_V6 and reads ri_energy_nj where supported.
* App Usage uses [SwiftUI selection context menus](https://developer.apple.com/documentation/swiftui/view/contextmenu(forselectiontype:menu:primaryaction:)) and the macOS SDK’s [proc_signal_with_audittoken](https://github.com/apple-oss-distributions/xnu/blob/main/libsyscall/wrappers/libproc/libproc.c) with SIGKILL after confirmation.
* The system management controller reader uses [IOConnectCallStructMethod](https://developer.apple.com/documentation/iokit/1514274-ioconnectcallstructmethod) for read-only access. Apple does not publish a stable per-model key list. The [macos-smc sensor measurements](https://github.com/sebhildebrandt/macos-smc/blob/main/docs/smc-keys.md) informed the choice of CPU, GPU and pack sensor families. Powerline discovers the available keys locally. It reads fan count from `FNum`, actual RPM from `F#Ac` and maximum RPM from `F#Mx`, with # standing for the controller index. It never writes to the controller. Hardware and operating system differences may limit readings.
* [ProcessInfo thermal state](https://developer.apple.com/documentation/foundation/processinfo/thermalstate-swift.enum) describes system thermal pressure. [Swift Charts](https://developer.apple.com/documentation/charts) renders the time series. [ChartProxy](https://developer.apple.com/documentation/charts/chartproxy) locates the time under the pointer on both cooling graphs.
* [Mach VM statistics](https://developer.apple.com/documentation/kernel/vm_statistics64_data_t) and [XNU pressure reporting](https://github.com/apple-oss-distributions/xnu/blob/main/bsd/kern/kern_memorystatus_notify.c) provide system memory measurements. [Metal working set guidance](https://developer.apple.com/documentation/metal/mtldevice/recommendedmaxworkingsetsize) and [MLX wired limits](https://ml-explore.github.io/mlx/build/html/python/_autosummary/mlx.core.set_wired_limit.html) describe GPU resource budgets and the system override. The optional change uses a fixed [administrator-authorized command](https://developer.apple.com/library/archive/documentation/AppleScript/Conceptual/AppleScriptLangGuide/reference/ASLR_cmds.html) for `iogpu.wired_limit_mb`. Powerline never collects a password.
* GPU sampling matches Metal’s registry ID to its accelerator via IOKit. It reads the optional PerformanceStatistics fields “In use system memory”, “Alloc system memory”, “Device Utilization %”, “Renderer Utilization %” and “Tiler Utilization %”. [Metal resource accounting](https://developer.apple.com/documentation/metal/mtldevice/currentallocatedsize) in the monitor itself does not provide other processes’ allocations. For per-process residency, Powerline looks up [XNU’s graphics footprint](https://github.com/apple-oss-distributions/xnu/blob/main/osfmk/kern/task.c) by name and units through the read-only [ledger template and entry queries](https://github.com/apple-oss-distributions/xnu/blob/main/bsd/kern/sys_generic.c) using the [v1 layout](https://github.com/apple-oss-distributions/xnu/blob/main/osfmk/kern/ledger.h). These optional interfaces are outside the stable Swift SDK. Coverage can change with macOS, permissions and hardware.

## Charging example

This example uses simulated readings. Of the 126.6 W entering the Mac, 116.8 W goes to the battery and 9.8 W powers the system.

![Example showing 126.6 watts split between a charging battery and the Mac](Charging-example.png)
