TachyonVR - the Umamusume edition of Buckshot Roulette VR (BuckshotVR), made for Tachyon's Laboratory.
Played from your own copy of the game; nothing of the game is shipped.

Install (two mods, both required for the Umamusume look):
  1. Tachyon's Laboratory: its tachyon_lab folder next to "Buckshot Roulette.exe"
     (the mod manager installs it; if you install it by hand, extract the whole ZIP there).
  2. This mod: override.cfg next to "Buckshot Roulette.exe", this tachyonvr folder beside it.
  The override.cfg loads both the VR mod and Tachyon's Laboratory. Installing it replaces
  the standalone override.cfg that came with Tachyon's Laboratory.
Uninstall: delete override.cfg and the tachyonvr folder from the game's "Buckshot Roulette_windows"
folder. To go back to plain BuckshotVR, install that mod instead (it uses its own override.cfg).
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
Shotgun: grab it, aim at the Dealer (Tachyon) or at your own head, pull the trigger; grab the fore-end with
your other hand and pump it to eject the shell (or press A).

Items (Tachyon's props in brackets) - grab one, then:
  phone (transceiver) - trigger to open, wait for the message, then grip the screen with the other hand and bend or pull it apart
  magnifier (loupe) - hold it by the handle and smash it down (the loupe breaks)
  expired medicine (candy) - trigger to open, grip the candy with your free hand and bring it to your mouth
  beer (canned coffee) - bring to your mouth
  carrot sticks - hold the box, squeeze the other grip to open it, then release that grip.
    Grip the exposed carrot with the free hand and bring its tip to your mouth.
    You can let go of the box once you have the carrot. Release the carrot early to put it back.
  handsaw (concentrate blade) - swipe it once across the barrel end
  adrenaline (pen injector) - stab your leg, cap first with your other hand
  handcuffs (ribbon) - push them toward Tachyon; inverter (catalyst) - pull the trigger / twist the dial
  Item box: grip the box, the item comes to your hand; a held item glows over a free square, let go there.

Your hands are Manhattan Cafe's gloves (hands/cafe_hand.glb, see hands/CREDITS.txt): her 3-bone fingers
map to the controller (index = trigger, middle/ring/little = grip, thumb = touching the stick or buttons;
grip + B/Y touch = middle finger). The game's posterization look is off in this version, so the anime
shading of Tachyon's characters and props comes through. Point an empty hand at the shotgun or an item
to highlight it, grip to take it.

If tachyon_lab is missing, TachyonVR falls back to the normal Dealer hands and the game's own posterized
look, so the VR mod still runs on its own.

Log: %APPDATA%/Godot/app_userdata/Buckshot Roulette/buckshotvr.log
Credits: BuckshotVR mod by pochkaman (made with Claude, Anthropic). Tachyon's Laboratory by its author.
Manhattan Cafe hand model from HandCafe.blend, exported by tools/export_cafe_hand.py.
Thanks to MSLaFaver for the original Buckshot Roulette VR experiment (CC0), which showed that the
game's engine can run OpenXR.
