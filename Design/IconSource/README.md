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

Generate all required `AppIcon.appiconset` PNG sizes from the canonical
1024×1024 source and populate the asset catalog filenames. Do not use the
full-color app icon in the menu bar.

Before committing, verify:

1. App icon at 16, 32, 128, 256, 512, and 1024 pixels.
2. Menu-bar glyph in light mode, dark mode, and Retina.
3. Icon-only, metric-label, stale/offline, and warning-indicator menu states.
4. No black or green pixels remain in the transparent app-icon corners.
