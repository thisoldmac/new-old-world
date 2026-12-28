---
page_id: settings-module-reference
title: Connections
description: Configure the listener and select named guest sessions without mixing machine identity with network reachability or application appearance.
doc_type: reference
audience: user
lifecycle: current
authority: [docs/architecture.md, docs/naming.md, docs/onboarding.md, contract/asyncapi.yaml]
module_ids: [settings]
source_dependencies: [now-host/Sources/Host/ModuleRegistry.swift, now-host/Sources/Host/NavigationLayout.swift, now-host/Sources/Host/GuestListener.swift, now-host/Sources/Host/ConnectionsModel.swift, now-host/Sources/Host/ConnectionsModuleView.swift, now-host/Sources/Host/UpdateProvider.swift, now-host/Sources/Host/OnboardingPortal.swift, now-host/Sources/Host/OnboardingView.swift, now-host/Sources/Host/ClassicSetupImageBuilder.swift, now-host/Sources/Host/AppearancePreferences.swift, now-host/Sources/Host/SettingsWindowController.swift, now-host/Sources/Host/HostSettingsView.swift, now-host/Sources/Host/HostSettingsNavigation.swift, now-host/Sources/Host/ContinuityConnectionDefaults.swift, now-guest-ppc/src/connection, now-guest-ppc/src/update, now-guest-ppc/src/core/prefs.c, now-guest-68k/src/ui/window.c]
media_ids: [settings-host, settings-ppc]
last_verified: 2026-12-28
---

<!-- now-doc-provenance: generated reviewed=false -->

# Connections

## What it does

Connections owns the host listener, named sessions, and **Set Up a New Mac…**
portal. On the macOS host it is the landing page of the Connections shelf. The
PowerPC Workshop separately provides Preferences and Connection pages, and
NOW-68K keeps connection controls in its main window.

The macOS application's own appearance, and a set of preferences that used to
sit inside individual modules, no longer live in this module. Choose
**New Old World > Settings…** or press **Command-,** to open the separate
Settings window: a pill switcher over Appearance (System, Light, or Dark
theme; Off, Clear, or Regular Liquid Glass — the glass choices fall back to
native material on macOS 13–25 and when Reduce Transparency or Increase
Contrast is enabled), Sidebar (row density, icon collapse, reset layout), MCP
(whether each transport starts automatically), Web (page-compatibility mode
and the private-destinations safety toggle), Logs (whether the event log
also writes to disk), and Defaults for New Connections (what a Continuity
pairing with a Mac it has never seen before starts with). Several modules —
MCP, Web, Logs — carry their own **Settings…** button that opens this window
already on their tab. Files and Screenshots keep their own in-module settings
panes; Continuity and Mirror keep their per-machine controls in-module.

![The macOS Connections module](../../../assets/screenshots/modules/settings/host.svg){ .now-placeholder }

## Availability

All three applications expose the connection state they own. Preference depth
differs; NOW-68K intentionally keeps its compact connection UI rather than the
PowerPC preference model.

The host keeps the sidebar arrangement and selected module when a guest
disconnects. Host-owned pages remain available, pages with retained machine
information identify it as offline, and live-only pages route recovery here or
offer **Start Listening**.

## On the modern Mac

The host starts and stops the listener, names simultaneous guests, selects the
active session, and reports duplicate-name or capacity refusals. Its setup
sheet can generate preferences, assemble a fork-preserving setup disk from
selected packages, and serve it temporarily over old-browser-compatible HTTP.

## On the classic Mac

PowerPC carries separate Connection and Preferences pages. Its Connection page
also compares the running application and active Extension with the exact
artifacts published by the connected host. A different development build of
the same release version is visible rather than collapsed into “current.”
NOW-68K shows host, port, timeout, health, status, and retained console
information in one window; it does not implement the update family.

![The PowerPC Preferences and Connection surfaces](../../../assets/screenshots/modules/settings/ppc.svg){ .now-placeholder }

## Common tasks

- [Configure a connection](../../how-to/configure-connection.md).
- [Set up a new PowerPC Mac](../../how-to/set-up-new-mac.md).
- [Recover a connection](../../how-to/recover-a-connection.md).
- [Upgrade, roll back, or remove NOW](../../how-to/upgrade-rollback-remove.md).

## Safety, consent, and privacy

The listener is plaintext and unauthenticated. Bind and advertise it only on a
trusted LAN; never forward it through a router.

The setup portal is also plaintext. It exposes fixed download routes rather
than uploads or directory listings; stop it when onboarding is complete.

Update artifacts are currently **unsigned**. The host recomputes their SHA-256
before advertising them and the guest verifies the transferred bytes, but that
proves integrity against the host's manifest, not publisher authenticity. The
local Connection page requires an explicit confirmation; console and remote
command paths cannot bypass it.

## Failure states

Revision mismatch, duplicate machine name, host unreachable, timeout, listener
busy, capacity reached, and stale selected session retain exact reasons.
Setup also retains missing-package, checksum-refusal, stale-selection, image
build, archive-tool, and server-start failures instead of offering a partial
disk as complete.

Updates retain no-offer, busy-transfer, identity mismatch, checksum mismatch,
disk-space, Finder-identity, exchange, and relaunch/restart states rather than
presenting a downloaded file as installed.

Extension restart state survives an application relaunch and clears only when
a later boot reports the installed resident identity active. On launch,
PowerPC also warns when it detects CarbonLib below the supported 1.6 floor;
**Don't Warn Again** suppresses that advisory without changing CarbonLib.

**Replace** leaves the old app running. **Install and Relaunch** opens the
replacement after closing the old app on compatible guests. The classic
Connections page offers **Keep Running** or **Relaunch** during application
installation. Extension updates always require a manual restart.

When the selected Mac confirms an automatic app relaunch, NOW waits
up to 30 seconds for that Mac before automatically selecting another.
During the gap, commands that need a selected Mac have no target.
You can select a different Mac immediately. A late reconnect leaves
that choice intact. The build check is separate from this selection.

A row carries a **Needs relaunch** badge from the moment an
install finishes until this Mac actually sees a reconnect report the new
build, and that state survives the disconnect a real relaunch causes: it
is tracked per machine, not per session, so it is still there if the
machine reconnects under a new session before being relaunched. The
notice underneath names the build waiting to be picked up and updates
itself the moment this Mac can confirm it.

## Machine identity

On first connection, the host offers a UUID. The guest writes it to
**System Folder → Preferences → NOW Machine ID** and reads it back.
Keep this file when replacing NOW. The UUID survives a change of address,
port or application name. The short machine ID is the address you can type.
The session ID expires when the connection ends.

To recover an older profile after upgrading or wiping a disk, disconnect
the original guest. Control-click the newly connected guest in Connections,
choose **Use Saved Profile**, select the old profile and confirm. NOW keeps
the new UUID and port, restores the old names and disconnects the guest.
After reconnecting, choose **Connect to Codex** on the PowerPC guest.
Check the saved name and short ID on the modern Mac before approving.
If the previous thread is still available, NOW reopens it. Unsent text
comes from **System Folder → Preferences → New Old World Drafts v1** on
the guest. Keep a backup of this file if you plan to wipe the disk.
A move to a new network address also requires fresh Codex approval.

## Current limitations

Two machines may have the same display label. Two simultaneous connections
cannot use the same UUID. Before using a cloned disk, quit NOW on the clone
and move **NOW Machine ID** out of its Preferences folder. Relaunch NOW
to get a new UUID. Keep the original disk unchanged.

An unreadable or damaged identity file produces a temporary session.
Check disk space and permissions. Back up the file before replacing it.
Older guests still rely on network details and can need separate ports.
The UUID identifies a profile on a trusted network. It cannot authenticate
a machine or distinguish copies of a disk used at different times.

Classic update signing, internet discovery, and host self-update are not
implemented. The connected host is the only provider, and the flow is not yet
metal-verified.

## For developers

See [connection sequence](../../../developer-guide/architecture/wire-contract.md#connection-sequence)
and [network threat model](../../../developer-guide/reference/security.md).
