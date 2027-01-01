EXCode is built with SwiptermKit. It is not affiliated with or endorsed by Swipterm.

SwiptermKit and Swipterm are Copyright (C) 2026 by nekohasekai, GPLv3 or later with an added term about the name
(see the LICENSE files here). If EXCode is ever given to anyone, the whole app must be released under GPLv3.

Changed from Swipterm on 2026-12-29: DarwinWorker/DarwinWorker.m, EXCode/Engine/ExtensionLauncher.swift,
and build.sh.

Changed from SwiptermKit 0.2.2026123102 on 2026-12-31: runner.patch counts purgeable space as free, and lets frameworks
of the host, such as CoreData, open files of the container. Since the same day it also keeps programs, such as rustc,
from taking over the default malloc zone (worker/heap.c). libdarwin_runner.dylib is built from that.
EXCode/Engine/DeviceHub.swift and EXCode/Views/DevicesPanel.swift follow Swipterm's device code (2026-12-31).

The files in EXCode/Device are also adapted from Swipterm (2026-12-29). Each says so at its top.
EXCode/Device/AppEntitlements.swift is adapted from Swipterm/Shared/AppEntitlements.swift (2027-01-01).
EXCode/Views/CertificateDialog.swift and EXCode/Device/MacDiscovery.swift are adapted from Swipterm too (2026-12-29).
The files in EXCode/Xcode that say so are adapted from Swipterm too (2026-12-29).
The XcodeAccounts helper and EXCode/Xcode/XcodeAccountAuth.swift are Swipterm’s too (2026-12-29).
