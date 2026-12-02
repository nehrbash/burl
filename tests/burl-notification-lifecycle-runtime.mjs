import assert from 'node:assert/strict';
import {cpSync, mkdirSync, mkdtempSync, readFileSync, rmSync, symlinkSync, writeFileSync} from 'node:fs';
import {tmpdir} from 'node:os';
import {join} from 'node:path';
import {spawnSync} from 'node:child_process';
import {test} from 'node:test';

const source = new URL('../', import.meta.url);
test('native notification closure, delegate locks and popup collapse', {skip: process.env.RUN_QML_NOTIFICATIONS !== '1'}, () => {
    const dir = mkdtempSync(join(tmpdir(), 'burl-notification-lifecycle-'));
    try {
        const root = join(dir, 'quickshell/qs');
        mkdirSync(root, {recursive: true});
        for (const name of ['components', 'services', 'utils', 'modules'])
            cpSync(new URL(name, source), join(root, name), {recursive: true});
        symlinkSync(new URL('assets', source).pathname, join(root, 'assets'));
        writeFileSync(join(root, 'components/misc/CustomShortcut.qml'), 'import QtQuick\nQtObject { property string name; property string description; signal pressed() }');
        writeFileSync(join(root, 'services/ShellState.qml'), 'pragma Singleton\nimport QtQuick\nQtObject { function anySidebarOpen() { return false; } }');
        writeFileSync(join(root, 'services/Hypr.qml'), 'pragma Singleton\nimport QtQuick\nQtObject { property bool focusedVisibleFullscreen: false; property bool anyNormalFullscreen: false; signal configReloaded(); property QtObject extras: QtObject { function batchMessage(messages) {} }; function reloadDynamicConfs() {} }');
        cpSync(new URL('tests/burl-notification-lifecycle.qml', source), join(root, 'shell.qml'));
        mkdirSync(join(dir, 'state/burl'), {recursive: true});
        writeFileSync(join(dir, 'state/burl/notifs.json'), '[]');
        const qml = join(process.env.HOME, '.guix-home/profile/lib/qt6/qml');
        const run = spawnSync('dbus-run-session', ['--', 'quickshell', '--no-color', '-p', join(root, 'shell.qml')], {
            encoding: 'utf8', timeout: 45000, maxBuffer: 4 * 1024 * 1024,
            env: {...process.env, QS_DISABLE_CRASH_HANDLER: '1', QT_QPA_PLATFORM: 'wayland',
                QML_IMPORT_PATH: qml, QML2_IMPORT_PATH: qml,
                XDG_CONFIG_HOME: join(dir, 'config'), XDG_CACHE_HOME: join(dir, 'cache'), XDG_STATE_HOME: join(dir, 'state')}
        });
        const output = run.stdout + run.stderr;
        assert.equal(run.status, 0, output);
        assert.match(output, /NOTIFICATION-LIFECYCLE-PASS/);
        assert.doesNotMatch(output, /LIFECYCLE-FAIL|TypeError|ReferenceError|RangeError|Binding loop|Cannot read property/);
        const saved = JSON.parse(readFileSync(join(dir, 'state/burl/notifs.json'), 'utf8'));
        assert.deepEqual(saved, []);
    } finally {
        rmSync(dir, {recursive: true, force: true});
    }
});
