# BigPictureHelper 🖥️🎮
![BigPictureHelper Icon](config/config.ico)

Simple Windows tray helper for switching between **PC mode** and **TV mode**, with optional auto-launch of Steam Big Picture.

Many setups keep a TV connected but unused most of the time. Before playing, you must enable extended display and switch audio to the TV, then revert everything afterward. This tool automates that workflow. ⚡


## What It Does 💡
- Adds a tray app with status:  
  <img src="config/icon_pc.ico" height="16"> / <img src="config/icon_tv.ico" height="16">
- Switches display mode (`extend` for TV, `internal` for PC) 🖥️➡️📺  
- Switches default output audio per selected profile 🔊  
- Optionally auto-runs Big Picture after a configurable delay when TV mode is enabled ⏱️  
- Returns to PC mode when Big Picture is closed 🔄


## Quick Start 🚀
1. Run `BigPictureHelper.lnk`, `BigPictureHelper.ps1`, or `BigPictureHelper.exe`
2. Open tray icon → **Open Config**
3. Select:
   - PC audio device
   - TV audio device
   - TV display
   - Hotkey (default: `Ctrl+Shift+B`) ⌨️
4. (Optional) Enable **Auto run Big Picture on TV mode** and set delay in ms ⏳
5. Save ✅
   
For startup behavior, you can use either script or exe mode:
- Running from `.ps1` keeps script-based startup compatibility.
- Running from `.exe` creates an exe startup shortcut, which usually gives better Startup icon/name representation in Task Manager.

<details>
<summary>📷 Config Window Screenshot</summary>

<p align="left">
  <img src="develop/screenshots/screenshot_config.png" width="400">
</p>
</details>


## Steam Controller Mapping (Recommended) 🎮
You can map a Steam controller action to the hotkey:

1. Open Steam Controller Layout for Desktop mode  
2. Choose a button (e.g., **Long Press R3**)  
3. Bind keyboard output to your configured hotkey (e.g., `Ctrl+Shift+B`)  
4. Save ✅

<details>
<summary>📷 Steam Controller Mapping Screenshot</summary>

<p align="left">
  <img src="develop/screenshots/screenshot_controller.png" width="400">
  <img src="develop/screenshots/screenshot_controller_layout.png" width="415">
</p>
</details>

Pressing that mapped action will trigger TV mode via the hotkey.  
It automatically switches back to PC mode when Big Picture closes or via tray menu.


## Setting Your Preferred Display in Steam Big Picture (Recommended) 🖥️


Big Picture Mode can change the primary display while active to make it easier to use your PC as both a desktop and a living room PC. 
When active, Steam will switch your primary display to the one selected in Preferred Display. Upon exiting Big Picture, it will return to the original display.


1. Open Steam → Big Picture Mode (controller icon top-right)  
2. Click **gear icon → Settings → Display** ⚙️  
3. Under **Preferred Display**, select your desired TV
4. **Save settings** ✅  

<details>
<summary>📷 Preferred Display Screenshot</summary>

<p align="left">
  <img src="develop/screenshots/screenshot_display.png" width="400">
</p>
</details>
 
## Tray Menu 🖱️
- `Status: PC mode` / `Status: TV mode`  
- `Switch to TV`  
- `Switch to PC`  
- `Open Config`  
- `Tools → Restart Manager`  
- `Tools → Stop Service`  
- `Exit`

<details>
<summary>📷 Tray Menu Screenshot</summary>

<p align="left">
  <img src="develop/screenshots/screenshot_tray.png">
</p>
</details>


## Hotkey Format (Sub-commands) ⌨️
Hotkey is a combination of modifier sub-commands + main key:
- Modifiers: `Ctrl`, `Shift`, `Alt`  
- Main key: `A-Z`, `0-9`, or `F1-F12`  

Examples:
- `Ctrl+Shift+B`  
- `Ctrl+Alt+F1`  
- `Shift+F5`

## Troubleshooting 🛠️
- Sometimes after a long gaming session, Steam may bug and the second screen can start flickering.
- Quick fix:
  1. Close the game.
  2. Return to PC mode.
  3. Reload the video driver with `Win + Shift + Ctrl + B`.

This usually restores the second screen without rebooting, but if it happens again, reboot fixes it.

---

### ⚠️ Disclaimer
This tool is currently in **alpha**. It may contain bugs or unexpected behavior.  
By using it, you acknowledge that you do so **at your own risk**.  
The author **is not responsible** for any damage to your system, data loss, or other issues.
