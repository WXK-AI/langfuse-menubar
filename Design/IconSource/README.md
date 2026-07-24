# Icon source handoff

Use these sources for the Langfuse Menubar icon workstream:

- `LangfuseMenubar-AppIcon-1024.png` is the canonical full-color macOS app
  icon. It is a 1024×1024 PNG with transparent corners.
- `LangfuseMenubar-AppIcon-transparent.png` is the higher-resolution
  1254×1254 transparent master.
- `LangfuseMenubar-AppIcon-master.png` is the original opaque concept render;
  do not ship it because its outer corners are black.
- `LangfuseMenubar-MenuBar-template.svg` is the matching monochrome menu-bar
  glyph. Import it into an Xcode image set with vector preservation enabled and
  render it as a template image so macOS supplies the correct light/dark color.

The full-color PNG slots in `LangfuseMenubar/Resources/Assets.xcassets/AppIcon.appiconset`
and the template glyph in `MenuBarIcon.imageset` were generated from these
sources. To regenerate, resize the canonical 1024×1024 source into each app-icon
slot, and rasterize the SVG at 18pt (1×/2×) with a transparent background. Do
not use the full-color app icon in the menu bar.

Before committing, verify:

1. App icon at 16, 32, 128, 256, 512, and 1024 pixels.
2. Menu-bar glyph in light mode, dark mode, and Retina.
3. Icon-only, metric-label, stale/offline, and warning-indicator menu states.
4. No black or green pixels remain in the transparent app-icon corners.
