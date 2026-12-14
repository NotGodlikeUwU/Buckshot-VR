Buckshot Roulette VR (BuckshotVR) - a VR mod for Buckshot Roulette, played from your own copy of the game.
This is the default mod. For the Umamusume edition made for Tachyon's Laboratory, install TachyonVR instead.

Install: Melty installs it (override.cfg next to "Buckshot Roulette.exe", this buckshotvr folder beside it).
Uninstall: delete override.cfg and the buckshotvr folder from the game's "Buckshot Roulette_windows" folder.
Needs an OpenXR runtime: Virtual Desktop (VDXR), Quest Link/Air Link, or SteamVR. Without a headset the game runs as normal.

SteamVR setup (for Index / Vive / any SteamVR headset)
  The mod uses Godot's built-in OpenXR with its default action map, so it already binds the standard
  SteamVR controllers (Valve Index, HTC Vive). You just have to make SteamVR the active OpenXR runtime:
    * Start SteamVR, then in its Settings > OpenXR set "SteamVR" as the active runtime
      (if you use a Quest over Virtual Desktop, you can instead keep "Virtual Desktop" there).
    * If you have a Quest, turn OFF "Meta Plugin Compatibility" (Settings > OpenXR), otherwise SteamVR
      hands the session back to Meta/Link instead of using SteamVR's own tracking.
    * Launch the game with the headset on / SteamVR running. If SteamVR isn't running, the mod silently
      falls back to flat play (the startup alert is disabled), so nothing blocks a normal desktop session.

Sound crackling / stuttering in VR
  If the picture is smooth but the sound crackles, the game is outputting to a VR/USB audio device whose
  buffer Godot 4.1 handles badly (fixed in Godot 4.3). Quick checks:
    * Windows Sound > the headset output device > Advanced: default format 48 kHz (Vive Deluxe Audio
      Strap: 44.1 kHz), 16 or 24 bit, stereo; turn audio enhancements off.
    * If the log's device list contains Voicemeeter or Virtual Audio Cable, the game is probably
      routed through a virtual input; pick the real output (the headset, "Steam Streaming Speakers",
      or your speakers) with the device setting below instead.
    * Or route the game to another device and let SteamVR mirror the audio: edit
      %APPDATA%/Godot/app_userdata/Buckshot Roulette/buckshotvr_settings.cfg and set
        [audio]
        device="Steam Streaming"
      (or "HyperX", "Speakers", ... a piece of the device name is enough; the full list is in
      buckshotvr.log's "audio: ... devices [...]" line; "Default" = the system default).
    * The log's "audio: mix ... output ... latency ... effects [...]" line shows what the driver chose.
  The mod asks for a 60 ms output latency and a 48 kHz mix, and re-selects the device 3 s after the VR
  session starts (SteamVR switches the Windows default to the headset as it starts).

Controls
  Left stick: walk            Right stick: smooth turn, press it to KICK (doors)
  Trigger + grip with an empty hand gives a thumbs-up.
  Touch A (right) or X (left) with your thumb while holding trigger and grip
  to make a fist. Lift your thumb to switch back to a thumbs-up.
  At the results prompt, press a face button, grip, trigger or stick to continue.
  Grip: grab                  Trigger: fire / use / click what you point at
  A: Enter                    Left stick press: recenter      Menu: Escape
Shotgun: grab it, aim at the Dealer or at your own head, pull the trigger; grab the fore-end with your
other hand and pump it to eject the shell (or press A).
Grab an item to use it.
Phone - trigger to open, wait for the message, then grip the screen with the other hand and bend or pull it apart.
Magnifier - hold it by the handle and smash it down;
Expired medicine - open with the trigger, grip the pill with your free hand and bring it to your mouth.
beer, cigarettes - bring to your mouth; handsaw - swipe it once across the barrel end; adrenaline - stab your leg;
handcuffs - push them toward the Dealer; inverter - pull the trigger.
Item box: grip the box, the item comes to your hand; a held item glows over a free square, let go there.

Your hands are a rigged hand model (hands/, see hands/CREDITS.txt). Fingers follow the controller: index =
trigger, middle/ring/little = grip, thumb = touching the stick or buttons; grip + B/Y touch = middle
finger. Point an empty hand at the shotgun or an item to highlight it, grip to take it.
Nothing of the game is shipped: the leg, every model and sound are read from your own installed game. Log: %APPDATA%/Godot/app_userdata/Buckshot Roulette/buckshotvr.log
Credits: mod by pochkaman (made with Claude, Anthropic). While the name machine is up your hand points its index finger: type with the fingertip.
Thanks to MSLaFaver for the original Buckshot
Roulette VR experiment (CC0), which showed that the game's engine can run OpenXR.
