# Installation

This repo uses git submodules. The simplest setup is:

```sh
git clone --recursive https://github.com/bamos/dotfiles.git
cd dotfiles
./bootstrap.sh
```

If you already cloned without submodules (or switched protocols), run:

```sh
git submodule sync --recursive
git submodule update --init --recursive
```

`bootstrap.sh` creates the symlinks in your home directory and bootstraps
additional programs.

## Hammerspoon app focus

**Option-A** silently enables focus mode on the current window's display,
centering it at 82.5% of the available width and full available height. It follows
app and window switches there, hiding other apps unless they have visible windows
on another display. Those apps stay visible on both displays.
Pressing the shortcut again selects the current display and reapplies the layout.

Moving or resizing windows on other displays leaves focus mode alone. On the
focused display, resizing or dragging within that display silently exits focus
mode; dragging to another display centers the window there after release.
Customize `.hammerspoon/focus_mode.lua` and reload Hammerspoon to apply changes.
Enable Accessibility access for Hammerspoon in macOS System Settings.

## Org clipboard paste

In graphical Emacs, **Command-V** and Evil `p`/`P` paste links, rich text, and
images into Org while removing inline text styling. Images are saved in an
`images/` directory beside the Org file and displayed inline; repeated pastes
reuse identical files. Copying Org links and images also makes them available
to other macOS apps.

Inline images fit within half the window's width without enlarging small images.
Drag an image's right edge to resize it while keeping its proportions; use `C-g`
to cancel or undo to revert a completed resize. Install Pandoc
(`brew install pandoc`) for rich-text pasting and Apple's command-line tools
for copying images and rich text to other apps.
