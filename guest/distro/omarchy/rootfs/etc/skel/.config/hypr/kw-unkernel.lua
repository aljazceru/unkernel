-- unkernel: what Hyprland needs on this machine's display, loaded last by
-- ~/.config/hypr/hyprland.lua. The host shows the display's picture without
-- virtio-gpu's cursor plane, so Hyprland draws the cursor itself; GTK's X
-- apps at scale 1 (Omarchy sets 2 for HiDPI laptops); and the theme's
-- colour instead of black until the shell, slow to start under emulation,
-- has drawn the wallpaper.
hl.config({
  cursor = {
    no_hardware_cursors = 1,
  },
  misc = {
    background_color = "rgb(1a1b26)",
  },
})
hl.env("GDK_SCALE", "1")
