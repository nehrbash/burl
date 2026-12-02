pragma ComponentBehavior: Bound

import QtQuick
import Quickshell
import Quickshell.Io
import Quickshell.Wayland
import Burl
import qs.components.misc

Scope {
    property alias lock: lock

    WlSessionLock {
        id: lock

        signal unlock

        onLockedChanged: {
            if (locked) {
                restartFlag.path = `${Quickshell.env("XDG_RUNTIME_DIR")}/burl-lock-on-start`;
                restartFlag.setText("locked\n");
            }
        }
        // Quickshell 0.3.2 omits lockedChanged when releasing the lock.
        onSecureChanged: {
            if (!secure) {
                CUtils.deleteFile(Qt.resolvedUrl(restartFlag.path));
                // FileView skips writes matching its cached contents.
                restartFlag.path = "";
            }
        }

        LockSurface {
            lock: lock
            pam: pam
        }
    }

    Pam {
        id: pam

        lock: lock
    }

    FileView {
        id: restartFlag
        preload: false
        // Detached writes can finish after an unlock or a replacement shell starts.
        blockWrites: true
    }

    Process {
        id: bootLockCheck

        // Keep recovery armed until the compositor confirms an unlock.
        command: ["sh", "-c", `test -f "$XDG_RUNTIME_DIR/burl-lock-on-start" && echo locked || true`]
        running: true
        stdout: StdioCollector {
            onStreamFinished: {
                if (text.trim() === "locked")
                    lock.locked = true;
            }
        }
    }

    Loader {
        asynchronous: true
        active: true
        onLoaded: active = false

        // Warm the screencopy backend before the lock needs it: it appears to
        // load async on first request, and the compositor refuses capture
        // once locked, so the lock's own first request can lose that race.
        sourceComponent: ScreencopyView {
            captureSource: Quickshell.screens[0]
        }
    }

    // qmllint disable unresolved-type
    CustomShortcut {
        // qmllint enable unresolved-type
        name: "lock"
        description: "Lock the current session"
        onPressed: lock.locked = true
    }

    // qmllint disable unresolved-type
    CustomShortcut {
        // qmllint enable unresolved-type
        name: "unlock"
        description: "Unlock the current session"
        onPressed: lock.unlock()
    }

    IpcHandler {
        function lock(): void {
            lock.locked = true;
        }

        function unlock(): void {
            lock.unlock();
        }

        function isLocked(): bool {
            return lock.locked;
        }

        target: "lock"
    }
}
