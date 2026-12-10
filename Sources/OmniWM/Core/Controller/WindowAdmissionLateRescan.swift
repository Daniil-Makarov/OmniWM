// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import Foundation

extension AXEventHandler {
    /// An app that is busy when its window appears (a Unity editor importing assets, for one) can stall every
    /// accessibility read until the fast admission retries run out. The window then stays on screen unmanaged until
    /// something rescans its app, so keep rescanning that app, further apart each time, while such a window is left.
    static let exhaustedAdmissionRescanDelays: [Duration] = [
        .seconds(2), .seconds(5), .seconds(10), .seconds(20), .seconds(30), .seconds(60)
    ]

    func rescanExhaustedAdmissionLater(pid: pid_t) {
        guard !isOwnProcessPid(pid), lifecycleQueries.exhaustedAdmissionRescans[pid] == nil else { return }
        let sleep = lifecycleQueries.exhaustedAdmissionRescanSleeper
        lifecycleQueries.exhaustedAdmissionRescans[pid] = Task { @MainActor [weak self] in
            for delay in Self.exhaustedAdmissionRescanDelays {
                try? await sleep(delay)
                guard !Task.isCancelled, let self else { return }
                guard hasExhaustedUntrackedAdmission(pid: pid) else { break }
                requestTargetedFullRescan(for: [pid])
            }
            guard !Task.isCancelled else { return }
            self?.lifecycleQueries.exhaustedAdmissionRescans[pid] = nil
        }
    }

    func hasExhaustedUntrackedAdmission(pid: pid_t) -> Bool {
        guard let controller else { return false }
        return admissionRetryStateByWindowId.contains { windowId, state in
            state.exhausted
                && state.expectedToken?.pid == pid
                && state.trigger.admitsUntrackedWindow
                && controller.workspaceManager.entry(forWindowId: Int(windowId)) == nil
        }
    }
}
