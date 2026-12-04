# LiftLink

Copying a link should be as easy as opening one.

I built LiftLink to copy links with a single shortcut across apps and effortlessly assemble context for humans and agents.

**[Download a preview](https://github.com/mattrossman/liftlink/releases)** · macOS 13+ on Apple Silicon

## Copy links

Hold **Control + Option** and click a link. A toast shows what you copied.

<img src="assets/link-copied-toast.png" width="318" alt="LiftLink toast confirming a copied GitHub link" />

Keep holding **Control + Option** while you click more links. When you paste, you'll get one URL per line. Release the shortcut to start a new set.

If LiftLink can't find a link, it tells you. For some link chips, LiftLink briefly opens the app's menu to copy the destination. If it can't verify what the app copied, the toast tells you the clipboard may have changed.

You can change the shortcut and sound from the menu bar.

## Getting started

1. Open the downloaded DMG and drag LiftLink to **Applications**.
2. Open LiftLink from **Applications**. If macOS can't verify the preview, go to **System Settings → Privacy & Security**, scroll down to **Security**, and click **Open Anyway** if you trust the download. [Apple's first-launch instructions](https://support.apple.com/102445)
3. When LiftLink asks for Accessibility access, click **Open Accessibility Settings** and grant LiftLink access. You can start copying links as soon as access is enabled. You may need to grant it again after an update.

To build from source, see [CONTRIBUTING.md](CONTRIBUTING.md).
