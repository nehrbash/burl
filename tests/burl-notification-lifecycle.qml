import QtQuick
import Quickshell
import Quickshell.Io
import Burl.Config
import qs.components
import qs.services
import qs.modules.notifications as Notifications

ShellRoot {
    id: root
    settings.watchFiles: false
    property var service: Notifs
    property var cases: ['no-view', 'two-locks', 'sender-close', 'button', 'swipe', 'expiry', 'clear-all', 'after-clear']
    property int caseIndex: 0
    property int phase: 0
    property int ticks: 0
    property var notice
    property var protocol
    property int closedSignals: 0
    property bool secondSent: false
    property bool renderPopup: false
    readonly property real popupHeight: popupLoader.item?.height ?? 0

    function check(condition, message) {
        if (!condition) {
            console.error('LIFECYCLE-FAIL', cases[caseIndex], phase, message);
            Qt.quit();
            throw new Error(message);
        }
    }
    function find(item, predicate) {
        if (predicate(item)) return item;
        for (const child of item.children ?? []) {
            const found = find(child, predicate);
            if (found) return found;
        }
        return null;
    }
    ScreenState { id: notificationState; modelData: Quickshell.screens[0] }
    Item { id: lockOne }
    Item { id: lockTwo }
    Process { id: sender }
    FloatingWindow {
        implicitWidth: 440
        implicitHeight: 720
        visible: root.renderPopup
        color: 'transparent'
        Item { id: unused }
        Loader {
            id: popupLoader
            anchors.top: parent.top
            anchors.right: parent.right
            active: root.renderPopup
            sourceComponent: Notifications.Wrapper {
                screenState: notificationState
                sidebarPanel: unused
                osdPanel: unused
                utilitiesPanel: unused
            }
        }
    }
    Timer {
        interval: 100
        repeat: true
        running: true
        onTriggered: {
            if (++root.ticks > 70) root.check(false, 'timed out');
            const name = root.cases[root.caseIndex];
            if (root.phase === 0) {
                root.renderPopup = root.caseIndex >= 3;
                sender.command = ['notify-send', '-a', 'lifecycle-test', '-t', '20000', name];
                sender.running = true;
                root.phase = 1;
                return;
            }
            if (root.phase === 1) {
                if (!Notifs.list.length) return;
                if (name === 'clear-all') {
                    if (!root.secondSent) {
                        sender.command = ['notify-send', '-a', 'lifecycle-test', '-t', '20000', 'clear-all-history'];
                        sender.running = true;
                        root.secondSent = true;
                        return;
                    }
                    if (Notifs.list.length < 2) return;
                    Notifs.list[1].popup = false;
                    if (Notifs.list[1].locks.size > 0) return;
                }
                root.notice = Notifs.list[0];

                if (name === 'two-locks' || name === 'sender-close') {
                    root.notice.lock(lockOne);
                    root.notice.lock(lockTwo);
                }
                if (root.renderPopup && (!root.notice.locks.size || root.popupHeight <= 0)) return;
                root.protocol = root.notice.notification;
                root.protocol.closed.connect(() => root.closedSignals++);
                if (name === 'clear-all') Notifs.list[1].notification.closed.connect(() => root.closedSignals++);
                root.phase = 2;
                return;
            }
            if (root.phase === 2) {
                if (name === 'sender-close') {
                    sender.command = ['dbus-send', '--session', '--type=method_call', '--print-reply', '--dest=org.freedesktop.Notifications', '/org/freedesktop/Notifications', 'org.freedesktop.Notifications.CloseNotification', 'uint32:' + root.notice.notificationId];
                    sender.running = true;
                } else if (name === 'button') {
                    const button = root.find(popupLoader.item, item => item.icon === 'close');
                    root.check(!!button, 'dismiss button missing');
                    button.clicked();
                } else if (name === 'swipe') {
                    const card = root.find(popupLoader.item, item => item.modelData === root.notice && item.expanded !== undefined);
                    const area = card.children.find(item => item.drag !== undefined);
                    root.check(!!area, 'swipe handler missing');
                    card.x = card.width * 2;
                } else if (name === 'expiry') {
                    root.notice.timer.interval = 100;
                    root.notice.timer.restart();
                } else if (name === 'clear-all') {
                    Notifs.closeAll();
                } else {
                    root.notice.close();
                    root.notice?.close();
                }
                root.phase = 3;
                return;
            }
            if (root.phase === 3) {
                if (name === 'sender-close' && !root.notice.closed) return;
                if (name === 'swipe') {
                    const card = root.find(popupLoader.item, item => item.modelData === root.notice && item.expanded !== undefined);
                    if (card.x < card.width) return;
                    card.children.find(item => item.drag !== undefined).released(null);
                }
                if (name === 'two-locks' || name === 'sender-close') {
                    root.check(root.notice.closed && Notifs.list.length === 1, 'locked notice destroyed');
                    root.notice.unlock(lockOne);
                    root.check(Notifs.list.length === 1, 'first unlock destroyed notice');
                    root.notice.unlock(lockTwo);
                }
                root.phase = 4;
                return;
            }
            if (root.phase === 4) {
                if (root.renderPopup && root.popupHeight > 0.01) return;
                if (name === 'swipe' || name === 'expiry') {
                    root.check(Notifs.list.length === 1 && !root.notice.closed, 'popup removal lost history');
                    if (root.notice.locks.size > 0) return;
                    root.notice.close();
                }
                root.phase = 5;
                return;
            }
            if (root.phase === 5) {
                if (Notifs.list.length > 0) return;
                root.check(Notifs.list.length === 0 && Notifs.popups.length === 0 && Notifs.notClosed.length === 0, 'stale notification model');
                root.check(root.closedSignals === (name === 'clear-all' ? 2 : 1), 'protocol closed ' + root.closedSignals + ' times');
                root.check(!root.renderPopup || root.popupHeight < 0.01, 'background remained visible');
                console.log('LIFECYCLE-CASE-PASS', name);
                root.closedSignals = 0;
                root.ticks = 0;
                root.caseIndex++;
                root.phase = root.caseIndex === root.cases.length ? 6 : 0;
            } else if (root.phase === 6 && root.ticks > 15) {
                console.log('NOTIFICATION-LIFECYCLE-PASS');
                Qt.quit();
            }
        }
    }
}
