import assert from 'node:assert/strict';
import {copyFileSync, existsSync, mkdirSync, mkdtempSync, readdirSync, rmSync, writeFileSync} from 'node:fs';
import {tmpdir} from 'node:os';
import {join, resolve} from 'node:path';
import {spawn, spawnSync} from 'node:child_process';
import {setTimeout as delay} from 'node:timers/promises';
import {test} from 'node:test';

test('unlock clears recovery state and a locked shell survives repeated replacement', {skip: process.env.RUN_QML_LOCK === '1' ? false : 'requires nested Hyprland'}, async () => {
    const dir = mkdtempSync(join(tmpdir(), 'burl-lock-recovery-'));
    const children = [];
    let output = '';
    const launch = (command, args, env) => {
        const child = spawn(command, args, {env, stdio: ['ignore', 'pipe', 'pipe']});
        child.stdout.on('data', data => { output += data; });
        child.stderr.on('data', data => { output += data; });
        children.push(child);
        return child;
    };
    const waitFor = async predicate => {
        for (let i = 0; i < 200; i++) {
            if (predicate()) return;
            await delay(50);
        }
        assert.fail('readiness timeout\n' + output);
    };
    const stop = async child => {
        if (child.exitCode !== null || child.signalCode !== null) return;
        child.kill('SIGTERM');
        await waitFor(() => child.exitCode !== null || child.signalCode !== null);
    };
    try {
        writeFileSync(join(dir, 'hypr.lua'), `hl.monitor({output='',mode='640x480@30',position='auto',scale=1})
hl.config({misc={allow_session_lock_restore=true,disable_hyprland_logo=true,disable_splash_rendering=true}})
`);
        const env = {...process.env, XDG_RUNTIME_DIR: dir,
            WAYLAND_DISPLAY: resolve(process.env.XDG_RUNTIME_DIR, process.env.WAYLAND_DISPLAY),
            AQ_DRM_DEVICES: '/dev/null', AQ_NO_KMS_REQUIREMENT: '1',
            HYPRLAND_NO_SD_NOTIFY: '1', HYPRLAND_NO_SD_VARS: '1'};
        delete env.HYPRLAND_INSTANCE_SIGNATURE;
        const compositor = launch('Hyprland', ['--config', join(dir, 'hypr.lua')], env);
        let display;
        await waitFor(() => {
            assert.equal(compositor.exitCode, null, output);
            display = readdirSync(dir).find(name => /^wayland-\d+$/.test(name));
            return !!display;
        });
        env.WAYLAND_DISPLAY = join(dir, display);
        env.QT_QUICK_BACKEND = 'software';
        env.QS_DISABLE_CRASH_HANDLER = '1';
        env.QML_IMPORT_PATH = join(process.env.HOME, '.guix-home/profile/lib/qt6/qml');
        env.QML2_IMPORT_PATH = env.QML_IMPORT_PATH;
        const root = join(dir, 'quickshell/qs');
        mkdirSync(join(root, 'modules/lock'), {recursive: true});
        mkdirSync(join(root, 'components/misc'), {recursive: true});
        copyFileSync(new URL('../modules/lock/Lock.qml', import.meta.url), join(root, 'modules/lock/Lock.qml'));
        writeFileSync(join(root, 'modules/lock/Pam.qml'), 'import QtQuick\nQtObject { property var lock }');
        writeFileSync(join(root, 'modules/lock/LockSurface.qml'), 'import QtQuick\nimport Quickshell.Wayland\nWlSessionLockSurface { property var lock; property var pam; color: "#242424" }');
        writeFileSync(join(root, 'components/misc/CustomShortcut.qml'), 'import QtQuick\nQtObject { property string name; property string description; signal pressed() }');
        writeFileSync(join(root, 'shell.qml'), `import QtQuick
import Quickshell
import Quickshell.Io
import qs.modules.lock
ShellRoot {
    Lock { id: controller }
    IpcHandler {
        target: "probe"
        function state(): string { return controller.lock.locked + "," + controller.lock.secure; }
        function acquire(): void { controller.lock.locked = true; }
        function release(): void { controller.lock.locked = false; }
    }
}`);
        let shell;
        const ipc = method => spawnSync('quickshell', ['ipc', '--pid', String(shell.pid), 'call', 'probe', method], {env, encoding: 'utf8', timeout: 2000});
        const start = async () => {
            shell = launch('quickshell', ['--no-color', '-p', join(root, 'shell.qml')], env);
            await waitFor(() => ipc('state').status === 0);
        };
        const flag = join(dir, 'burl-lock-on-start');
        const acquire = async () => {
            assert.equal(ipc('acquire').status, 0, output);
            await waitFor(() => ipc('state').stdout.trim() === 'true,true');
            assert.equal(existsSync(flag), true, 'secured lock must arm recovery');
        };
        const release = async () => {
            assert.equal(ipc('release').status, 0, output);
            await waitFor(() => ipc('state').stdout.trim() === 'false,false');
            assert.equal(existsSync(flag), false, 'successful unlock must disarm recovery');
        };
        await start();
        assert.equal(ipc('state').stdout.trim(), 'false,false');
        for (let i = 0; i < 3; i++) {
            await acquire();
            await release();
        }
        await stop(shell);
        await start();
        await delay(250);
        assert.equal(ipc('state').stdout.trim(), 'false,false', 'unlocked restart must stay unlocked');
        await acquire();
        for (let i = 0; i < 2; i++) {
            shell.kill('SIGKILL');
            await waitFor(() => shell.signalCode !== null);
            assert.equal(existsSync(flag), true);
            await start();
            await waitFor(() => ipc('state').stdout.trim() === 'true,true');
            assert.equal(existsSync(flag), true, 'startup must not consume recovery state');
        }
        await release();
        await stop(shell);
        writeFileSync(flag, '');
        await start();
        await waitFor(() => ipc('state').stdout.trim() === 'true,true');
        await release();
        assert.doesNotMatch(output, /TypeError|ReferenceError|Failed to load configuration|saveFailed/);
    } finally {
        for (const child of children.reverse()) {
            if (child.exitCode === null && child.signalCode === null) child.kill('SIGKILL');
        }
        await delay(100);
        rmSync(dir, {recursive: true, force: true});
    }
});
