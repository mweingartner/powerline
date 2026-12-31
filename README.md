# Powerline

Powerline is a native macOS app for following power from the charger to the battery and the rest of the Mac. See how much power apps use, when the fans spin up, and how a build or a local AI model changes CPU load, GPU memory, temperature and battery life.

**[Download Powerline 2.10.1 for macOS](https://github.com/mweingartner/powerline/releases/download/v2.10.1/Powerline-2.10.1.dmg)** · [Release notes and checksum](https://github.com/mweingartner/powerline/releases/tag/v2.10.1) · [Build from source](#build-and-run) · [User guide](Documentation/Guide.md) · [MIT license](LICENSE)

Requires **macOS 26 or later**. The universal app includes Apple silicon and Intel binaries. Powerline is signed with Developer ID and notarized by Apple.

## Install

1. Quit any running copy of Powerline and open the downloaded **Powerline-2.10.1.dmg**.
2. Drag **Powerline** to **Applications**, then eject the disk image.
3. Open **Powerline** from Applications. To keep it in the menu bar, open **Settings → Menu Bar**.

**Updating from 2.9.3 or earlier?** Install this version manually once. On 2.10.0 or later, choose **Powerline → Check for Updates…**.

Powerline checks GitHub daily. To let it download and install new versions automatically, turn on **Settings → Software Update → Download and install updates in the background**. This option starts off. Powerline waits for recordings and movie exports to finish before restarting. [How updates work](Documentation/Guide.md#software-updates)

![Powerline Overview showing a charging battery, a split power flow, temperatures, fan speeds, GPU memory, a 15-minute chart and the five highest-power apps](Documentation/Overview.png)

*Overview with sample data. The adapter connection supports 96 W. Of the 88.4 W arriving at the Mac, 59.8 W charges the battery and 28.6 W runs the system.*

## Build and run

Use a Mac running macOS 26 or later and a recent Xcode with the macOS 26 SDK or newer. Powerline 2.10.1 was built and tested on Apple silicon with Xcode 27.3. The Xcode project and shared scheme are included. Xcode fetches [Sparkle](https://sparkle-project.org/) through Swift Package Manager the first time you build. The [Sparkle license](Powerline/Sparkle-LICENSE.txt) is included in the app.

```sh
git clone https://github.com/mweingartner/powerline.git
cd powerline
open Powerline.xcodeproj
```

Select the **Powerline** scheme and **My Mac**, then press **⌘R**. For a release build from Terminal, run these commands from the project directory.

```sh
xcodebuild -project Powerline.xcodeproj -scheme Powerline \
  -configuration Release -destination 'platform=macOS' \
  -derivedDataPath .build/Release build
open .build/Release/Build/Products/Release/Powerline.app
```

For everyday use, quit the development copy and drag the built **Powerline.app** into **Applications**. Launch it there before enabling **Launch at login**. Local builds use ad hoc signing by default. Monitoring works without an administrator password.

## Explore the Mac

| Panel | Shortcut | What you can do |
| --- | --- | --- |
| Overview | ⌘1 | Trace power flow, check cooling and GPU memory, and see the top apps by estimated power. |
| Battery | ⌘2 | Compare charge, maximum capacity, cycle count, health, pack temperature, voltage and current with the adapter’s negotiated limits. |
| App Usage | ⌘3 | Sort apps or individual processes by estimated watts, energy, CPU, memory and wakeups. Inspect helper processes and export a CSV. |
| History | ⌘4 | Compare the last 15 minutes through seven days. Follow charging, temperature, fan starts, memory pressure and model activity on the same timeline. |
| Memory | ⌘5 | Inspect unified memory, swap and the GPU budget. Estimate how model weights, context size and cache precision affect memory needs. |
| Local Models | ⌘6 | See loaded model instances, GPU footprint, inference activity and output speed for supported local servers. |
| Processors | ⌘7 | Inspect individual CPU cores, GPU activity and Neural Engine memory traffic. [See the processor graphs](Documentation/Processors.png). |
| Recordings | ⌘8 | Record a workload, inspect highs and lows, scrub through playback and export a QuickTime movie. |

### Keep an eye on power from the menu bar

Choose **Settings → Menu Bar → Show** to display the battery percentage, Mac power draw or both. The stacked layout also offers a vertical battery icon.

| Side by side | Stacked | Vertical battery |
| --- | --- | --- |
| ![Battery and watts side by side](Documentation/MenuBarReadings.png) | ![Charge above watts](Documentation/MenuBarStacked.png) | ![Upright battery beside charge and watts](Documentation/MenuBarVertical.png) |

Turn on **Replace the macOS Battery menu** for a single [combined menu](Documentation/BatteryMenu.png) with power flow, Energy Mode, app estimates and Battery Settings. Choose **Open Powerline** to bring back the dashboard and Dock icon. Close the windows to keep monitoring in the menu bar. A normal quit restores Apple’s item.

[Launch at login](Documentation/LaunchAtLogin.png) is independent of menu replacement. Replacement uses an undocumented macOS preference. See the [setup and recovery notes](Documentation/Guide.md#replace-the-battery-menu) if your system restricts changes.

## Record a workload

1. Press **⇧⌘R** to start a session. Run a build, render a video or send a prompt to a local model.
2. Press **⇧⌘R** again to stop. Open **Recordings** and choose **Highs & Lows** to jump to a peak, such as maximum fan RPM or the hottest CPU reading.
3. Drag the playhead or use the arrow keys to step between samples. Rename the session for later comparison, or export a silent H.264 QuickTime movie.

![Session playback comparing output speed with GPU utilization, Mac power and GPU temperature at the playhead](Documentation/RecordedRates.png)

[Sample QuickTime export](Documentation/RecordedRates.mov) · [Session summary](Documentation/SessionExtremes.png) · [Playback guide](Documentation/Guide.md#recordings)

### Local AI models

Powerline checks **Ollama** on port `11434` and **LM Studio** on port `1234` by default. Start the server, load a model, then open **Local Models**. The gear on each server card lets you change its local port or disable checks. The optional Chatter integration starts disabled.

- [Live inference](Documentation/AutomaticRates.png) distinguishes loaded models from observed generation and shows tokens per second. Estimates marked **≈** use local connection counters and runtime signals. Output packets can contain multiple tokens. The optional [Python helper](Integration/powerline_metrics.py) accepts client-reported counts and timing.
- [Model history](Documentation/Model-history-example.png) shows load and unload events and memory over time. Overlay power, GPU utilization, GPU temperature and fans to compare workloads. Hardware readings apply to the whole Mac.
- Ollama reports its own GPU memory figures. For LM Studio, Powerline can use a matched worker’s graphics footprint. Shared buffers, incomplete permissions and ambiguous workers can limit attribution.

## How to read the numbers

- **Watts** measure power at a point in time. **Watt-hours** measure energy over an interval. The menu bar’s wattage is the Mac’s system load, excluding battery charging.
- Per-app power comes from readable process energy counters. Display power and shared system work can fall outside those counters, so the app list may not add up to the Mac’s total.
- CPU graphs show individual cores. GPU utilization is device-wide. Neural Engine charts show observed memory traffic. Availability varies by chip, Mac model and macOS version. Missing measurements appear as a dash.
- Metal’s recommended working set is a planning estimate. GPU memory figures can overlap. See [GPU memory accounting](Documentation/Guide.md#gpu-memory) and [sensor sources](Documentation/Guide.md#references-and-implementation) for details.

## Privacy and system controls

Update checks contact GitHub for a signed release feed. Powerline sends no sensor readings, model details or recordings with these requests. You can review each update or opt in to background installation.

Powerline runs outside App Sandbox to read system and process counters. It keeps its data in `~/Library/Application Support/Powerline/`. Power and model history roll off after seven days. Saved sessions remain until you delete them.

**Record model history** is on by default. Model and instance names can appear in history, recordings and exported movies. Powerline reads local server metadata and performance signals without storing prompts or generated text. Server credentials stay in memory. You can disable model history and inference timing separately in **Settings → Privacy**. Review exports before sharing them, especially App Usage CSVs containing process names and IDs.

Monitoring is read-only. The following actions require an explicit choice.

- **Kill** immediately stops the selected app or process after confirmation. Unsaved work can be lost.
- Changing **Energy Mode** or the **GPU wired memory limit** requires administrator approval. Powerline leaves the GPU limit alone until you apply a change. A high limit can leave macOS short of memory. Read the [GPU limit guide](Documentation/Guide.md#gpu-wired-memory) before adjusting it.

## Development and tests

The SwiftUI app lives in [Powerline](Powerline/), with sensor readers and data models in [Model](Powerline/Model/) and panel code in [Views](Powerline/Views/). Use XcodeGen to regenerate the checked-in project from [project.yml](project.yml) if you change the source layout.

```sh
# Swift unit tests
xcodebuild -project Powerline.xcodeproj -scheme Powerline \
  -destination 'platform=macOS' -derivedDataPath .build/Tests \
  test -only-testing:PowerlineTests

# Optional Python integration tests
python3 -B -m unittest discover -s Integration
```

For the complete suite, omit `-only-testing:PowerlineTests` and run with an unlocked desktop. UI tests interact with the menu bar and windows, and process-control tests use disposable workers. See the [testing notes](Documentation/Guide.md#building-and-testing) for coverage and fixtures.

See [Publishing an update](Documentation/Releasing.md) for the signed GitHub release workflow.

## License

Copyright © 2026 Michael Weingartner. Powerline is distributed under the [MIT License](LICENSE).
