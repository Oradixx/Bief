---
name: Bief website
description: A marine print framing the real Bief menu bar panel.
colors:
  ink: "#092c42"
  text: "#324e5e"
  teal: "#006f77"
  paper: "#fbf8ef"
  foam: "#88e7da"
  rule: "#163e5038"
typography:
  display:
    fontFamily: "Source Serif, Georgia, serif"
    fontSize: "clamp(4rem, 6.85vw, 6rem)"
    fontWeight: 550
    lineHeight: 0.99
    letterSpacing: "-0.04em"
  heading:
    fontFamily: "Source Serif, Georgia, serif"
    fontSize: "clamp(3rem, 5.25vw, 5.2rem)"
    fontWeight: 550
    lineHeight: 0.99
    letterSpacing: "-0.04em"
  body:
    fontFamily: "Manrope, sans-serif"
    fontSize: "1.1rem"
    fontWeight: 500
    lineHeight: 1.65
rounded:
  action: "0.82em"
  screenshot: "1rem"
spacing:
  action-gap: "0.85rem"
  chapter: "clamp(4rem, 8vw, 8rem)"
components:
  download:
    backgroundColor: "{colors.ink}"
    textColor: "#ffffff"
    rounded: "{rounded.action}"
    padding: "0 1.4em"
  homebrew:
    textColor: "{colors.ink}"
    rounded: "{rounded.action}"
    padding: "0 1.4em"
---

# Design System: Bief website

## Overview

**Creative North Star: "The waterline"**

A tiny red sail crosses the open sea beneath the menu panel and reaches sheltered water at the end of the installation guide. Between the two prints, the reader moves the waterline in a five-hour quota example.

This system belongs to the website. Only the name, icon, product facts and screenshots come from the app. Keep the prints decorative so the page makes sense with images disabled.

## Colors

- **Ink** carries headlines, links, the download button and the full-width forecast section.
- **Paper** extends the unprinted sky to the page edges. Keep text clear of the wave and headlands.
- **Teal** marks emphasis and focus on paper. Use **foam** against ink.
- **Text** softens longer paragraphs. **Rule** divides sections and disclosure rows.
- The red sail belongs to the illustration. The app screenshots retain their own colors.

## Typography

Source Serif 4 at optical size 60 gives the title its narrow strokes and large counters. A short italic phrase at weight 490 follows the upright opening of each heading. Manrope carries navigation, body text and actions. Reserve monospace for commands and filenames. Serve the Latin WOFF2 files locally with their OFL notices.

## Layout

Use an 84% reading area capped at 1240px. The crest occupies the right edge, with the panel in front of it. Keep the lighthouse below the download notes. At 1120px, remove the extra birds from the sky. At 940px, compact the actions and panel. At 760px and below, put the actions above the panel, keep the wave on the right and stack the chapters. At 370px, tighten the control spacing.

## Elevation & Depth

Use soft offset shadows for the menu strip, its panel and the setup screenshot. Separate long sections with whitespace and fine rules. The two marine prints run edge to edge.

## Motion

The opening swell and gulls follow the scroll position. The harbor settles around the red sail as it comes into view. Use native scroll timelines where supported. The token bars draw in sequence, the dial fills to the example reading and the setup screenshot settles once on entry. Direct input interrupts the fill. Keep all copy and actions visible, preserve native scrolling and use the final still composition with reduced motion.

Between the token chart and the dial, the red sail follows the position and tangent of the illustrated waterline. Update only while the scene is visible. The launcher icons arrive in order, then an ink line circles the first quota button on the setup screen. The same stroke draws the waves below the privacy heading. In the static version the boat sits at the center and the ink marks are complete.

## Shapes

The app icon supplies the arc and the wave. Use rounded rectangular actions, a small pointer under the gauge and a circular opening for the water level. Preserve the proportions of the panel and screenshots.

## Components

- **Navigation.** Keep the repository link visible on phones. Escape closes the expanded menu. Without JavaScript, expose all links.
- **Download.** Pair a solid ZIP link with an outlined Homebrew anchor. Keep the compilation note beside the actions.
- **Panel.** The gauge toggles the sample panel. The screenshot opens at full size. The crop assumes the 776 × 1458 public image. Recheck the pointer and crop when replacing it.
- **Model breakdown.** Use the public panel’s seven-day sample. Align the model names and percentages on either side of a common 0–100% scale. Keep all values readable in text and label the example period.
- **Forecast.** A native range drives the arc, water level and text. Switch the lettering from paper to ink below the waterline. The starting example uses 24% after 140 minutes of a 300-minute window. Keep the estimate readable without motion.
- **Local model preview.** Pair the switch with an explicit load state and a visible release note. Keep focus during the simulated operation and ignore repeated clicks until it completes. Never connect to a visitor’s model server.
- **Quick Launch.** Label the simulation, keep names under the icons and announce each action. Remove the chosen shortcut and move keyboard focus to a remaining app or Reset demo. The demonstration never launches software.
- **Privacy.** Use native disclosures. Include the access and retention details with the feature they explain.
- **Installation.** Keep shell commands selectable and allow wrapping on small screens. Announce copy success and select the commands if clipboard access fails.

## Do's and Don'ts

### Do

- **Do** keep the opening actions visible before scrolling on common phone sizes.
- **Do** honor reduced motion and provide keyboard focus on both ink and paper.
- **Do** check screenshots against the public release when updating the download links.

### Don't

- **Don't** bake headings, controls or instructions into the artwork.
- **Don't** introduce remote fonts, tracking pixels or third-party scripts.
- **Don't** present the demo as a reading of the visitor’s accounts.
