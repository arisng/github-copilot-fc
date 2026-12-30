#!/usr/bin/env node
// Serve a prototype folder on a loopback port after stopping stale servers.
//
//   node tools/serve.mjs [--port 8765] [--bind 127.0.0.1] [--title "Prototype"] [--stop]
//
// Windows binds python http.server with SO_REUSEADDR, so a stale server from an
// earlier session (another checkout, an evidence folder, a dead terminal) keeps
// its bind and joins a freshly started one; requests then reach whichever
// socket wins ("Empty reply from server", or a green run against another
// checkout's pages). Every python http.server already listening on the port is
// stopped first; --stop only stops those listeners and exits. A listener that
// is not a python http.server is reported and left running (exit 1).
//
// Cross-platform: Windows uses PowerShell/CIM for listener and adapter
// discovery and raises a best-effort Windows toast with the URL. macOS and
// Linux use lsof/ss plus os.networkInterfaces and skip the toast.

import { spawn, spawnSync } from 'node:child_process';
import { networkInterfaces } from 'node:os';
import path from 'node:path';
import process from 'node:process';
import { fileURLToPath } from 'node:url';

const isWindows = process.platform === 'win32';
const protoDir = path.resolve(path.dirname(fileURLToPath(import.meta.url)), '..');
const sleep = (ms) => new Promise((resolve) => setTimeout(resolve, ms));

function usage() {
  return 'Usage: node tools/serve.mjs [--port 8765] [--bind 127.0.0.1] [--title NAME] [--stop]';
}

function fail(message) {
  console.error(message);
  process.exit(1);
}

function parseArgs(argv) {
  const opts = { port: 8765, bind: '127.0.0.1', title: 'Prototype server', stop: false };
  for (let i = 0; i < argv.length; i += 1) {
    const raw = argv[i];
    let arg = raw;
    let value;
    if (arg.startsWith('--') && arg.includes('=')) {
      value = arg.slice(arg.indexOf('=') + 1);
      arg = arg.slice(0, arg.indexOf('='));
    }
    const takeValue = () => {
      if (value !== undefined) return value;
      i += 1;
      if (i >= argv.length) fail(`Missing value for ${arg}`);
      return argv[i];
    };
    switch (arg) {
      case '--port': {
        const portText = takeValue();
        const port = Number(portText);
        if (!Number.isInteger(port) || port < 1 || port > 65535) fail(`Invalid port: ${portText}`);
        opts.port = port;
        break;
      }
      case '--bind':
        opts.bind = takeValue();
        break;
      case '--title':
        opts.title = takeValue();
        break;
      case '--stop':
        opts.stop = true;
        break;
      case '--help':
      case '-h':
        console.log(usage());
        process.exit(0);
        break;
      default:
        fail(`Unknown argument: ${raw}`);
    }
  }
  return opts;
}

function run(command, args) {
  const result = spawnSync(command, args, { encoding: 'utf8', windowsHide: true });
  return {
    ok: result.status === 0,
    status: result.status,
    stdout: result.stdout || '',
    stderr: result.stderr || '',
    error: result.error,
  };
}

function windowsListeners(port) {
  const script = [
    "$ErrorActionPreference = 'SilentlyContinue'",
    `$ids = @(Get-NetTCPConnection -State Listen -LocalPort ${port} | Select-Object -ExpandProperty OwningProcess -Unique)`,
    '$out = @()',
    'foreach ($id in $ids) {',
    '  $proc = Get-CimInstance Win32_Process -Filter "ProcessId=$id"',
    '  if ($null -ne $proc) { $out += [pscustomobject]@{ pid = [int]$id; name = [string]$proc.Name; commandLine = [string]$proc.CommandLine } }',
    '}',
    "if ($out.Count -eq 0) { '[]' } else { ConvertTo-Json -InputObject @($out) -Compress }",
  ].join('\n');
  const result = run('powershell.exe', ['-NoProfile', '-NonInteractive', '-Command', script]);
  const stdout = result.stdout.trim();
  if (!stdout) return result.ok ? [] : null;
  try {
    const parsed = JSON.parse(stdout);
    return Array.isArray(parsed) ? parsed : [parsed];
  } catch {
    return null;
  }
}

function posixListeners(port) {
  const pids = new Set();
  const lsof = run('lsof', ['-nP', `-iTCP:${port}`, '-sTCP:LISTEN', '-t']);
  if (lsof.stdout.trim()) {
    for (const token of lsof.stdout.trim().split(/\s+/)) {
      const pid = Number(token);
      if (Number.isInteger(pid) && pid > 0) pids.add(pid);
    }
  } else if (lsof.error) {
    const ss = run('ss', ['-ltnp', `sport = :${port}`]);
    if (ss.error) return null;
    for (const match of ss.stdout.matchAll(/pid=(\d+)/g)) pids.add(Number(match[1]));
  }
  const listeners = [];
  for (const pid of pids) {
    const command = run('ps', ['-p', String(pid), '-o', 'command=']);
    const commandLine = command.stdout.trim();
    const name = path.posix.basename((commandLine.split(/\s+/)[0] || '').replace(/^["']|["']$/g, ''));
    listeners.push({ pid, name, commandLine });
  }
  return listeners;
}

function listListeners(port) {
  return isWindows ? windowsListeners(port) : posixListeners(port);
}

function isPythonHttpServer(listener) {
  const commandLine = String(listener.commandLine || '');
  const name = String(listener.name || '');
  const pythonName = /^python[\w.-]*(\.exe)?$/i.test(name);
  const pythonCommand = /(^|[\\/\s"'])python[\w.-]*(\.exe)?(?=["'\s]|$)/i.test(commandLine);
  return (pythonName || pythonCommand) && /\bhttp\.server\b/i.test(commandLine);
}

function stopListeners(port) {
  const listeners = listListeners(port);
  if (listeners === null) {
    console.error(`Could not inspect listeners on port ${port} (no lsof or ss available).`);
    return 'error';
  }
  let stopped = 0;
  for (const listener of listeners) {
    if (listener.pid === process.pid) continue;
    const label = listener.commandLine || listener.name || 'unknown';
    if (!isPythonHttpServer(listener)) {
      console.error(`Port ${port} is held by PID ${listener.pid} (${listener.name || 'unknown'}), which is not a python http.server:`);
      console.error(`  ${label}`);
      console.error('Free the port and run the task again.');
      return 'blocked';
    }
    console.log(`Stopping http.server on port ${port}: PID ${listener.pid} (${label})`);
    try {
      process.kill(listener.pid, 'SIGKILL');
    } catch {
      // already gone
    }
    stopped += 1;
  }
  return stopped > 0 ? 'stopped' : 'none';
}

async function waitForPortFree(port) {
  for (let attempt = 0; attempt < 25; attempt += 1) {
    const listeners = listListeners(port);
    if (listeners && listeners.length === 0) return true;
    await sleep(100);
  }
  return false;
}

function windowsLanAddresses() {
  const script = [
    "$ErrorActionPreference = 'SilentlyContinue'",
    '$out = @()',
    "foreach ($adapter in @(Get-NetAdapter -Physical | Where-Object { $_.Status -eq 'Up' })) {",
    '  $addresses = @(Get-NetIPAddress -AddressFamily IPv4 -InterfaceIndex $adapter.ifIndex | Where-Object { $_.IPAddress -notlike "127.*" -and $_.IPAddress -notlike "169.254.*" })',
    '  foreach ($address in $addresses) { $out += [pscustomobject]@{ name = [string]$adapter.Name; address = [string]$address.IPAddress } }',
    '}',
    "if ($out.Count -eq 0) { '[]' } else { ConvertTo-Json -InputObject @($out) -Compress }",
  ].join('\n');
  const result = run('powershell.exe', ['-NoProfile', '-NonInteractive', '-Command', script]);
  const stdout = result.stdout.trim();
  if (!stdout) return [];
  try {
    const parsed = JSON.parse(stdout);
    return Array.isArray(parsed) ? parsed : [parsed];
  } catch {
    return [];
  }
}

function nodeLanAddresses() {
  const addresses = [];
  for (const [name, entries] of Object.entries(networkInterfaces())) {
    for (const entry of entries || []) {
      if (entry.family !== 'IPv4' || entry.internal) continue;
      if (entry.address.startsWith('169.254.')) continue;
      addresses.push({ name, address: entry.address });
    }
  }
  return addresses;
}

function escapeXml(text) {
  return String(text)
    .replace(/&/g, '&amp;')
    .replace(/</g, '&lt;')
    .replace(/>/g, '&gt;')
    .replace(/"/g, '&quot;')
    .replace(/'/g, '&apos;');
}

function sendWindowsToast(title, bodyLines, url) {
  const xml = `<toast activationType="protocol" launch="${escapeXml(url)}"><visual><binding template="ToastGeneric"><text>${escapeXml(title)}</text>${bodyLines
    .map((line) => `<text>${escapeXml(line)}</text>`)
    .join('')}</binding></visual></toast>`;
  const payload = Buffer.from(xml, 'utf8').toString('base64');
  const inner = [
    "$ErrorActionPreference = 'Stop'",
    `$xmlText = [Text.Encoding]::UTF8.GetString([Convert]::FromBase64String('${payload}'))`,
    '$null = [Windows.UI.Notifications.ToastNotificationManager, Windows.UI.Notifications, ContentType = WindowsRuntime]',
    '$null = [Windows.UI.Notifications.ToastNotification, Windows.UI.Notifications, ContentType = WindowsRuntime]',
    '$null = [Windows.Data.Xml.Dom.XmlDocument, Windows.Data.Xml.Dom.XmlDocument, ContentType = WindowsRuntime]',
    '$xml = New-Object Windows.Data.Xml.Dom.XmlDocument',
    '$xml.LoadXml($xmlText)',
    '$toast = New-Object Windows.UI.Notifications.ToastNotification $xml',
    "[Windows.UI.Notifications.ToastNotificationManager]::CreateToastNotifier('{1AC14E77-02E7-4E5D-B744-2EB1AE5198B7}\\WindowsPowerShell\\v1.0\\powershell.exe').Show($toast)",
  ].join('\n');
  const encoded = Buffer.from(inner, 'utf16le').toString('base64');
  const result = run('powershell.exe', ['-NoProfile', '-NonInteractive', '-EncodedCommand', encoded]);
  if (!result.ok) {
    const detail = `${result.stderr || result.stdout || ''}`.trim().split(/\r?\n/)[0];
    throw new Error(detail || `powershell.exe exited ${result.status}`);
  }
}

function findPython() {
  const candidates = isWindows ? ['python', 'python3'] : ['python3', 'python'];
  for (const candidate of candidates) {
    if (run(candidate, ['--version']).ok) return candidate;
  }
  return null;
}

function endpoint(bind, port) {
  const host = bind.includes(':') && !bind.startsWith('[') ? `[${bind}]` : bind;
  return `http://${host}:${port}/`;
}

async function main() {
  const opts = parseArgs(process.argv.slice(2));
  const { port, bind } = opts;

  const outcome = stopListeners(port);
  if (outcome === 'blocked' || outcome === 'error') process.exit(1);

  if (!(await waitForPortFree(port))) {
    const remaining = listListeners(port);
    const pids = (remaining || []).map((listener) => listener.pid).join(', ');
    console.error(`Port ${port} is still held by PID(s) ${pids || 'unknown'}.`);
    process.exit(1);
  }

  if (opts.stop) {
    console.log(outcome === 'stopped' ? `Port ${port} is free.` : `No http.server is listening on port ${port}.`);
    process.exit(0);
  }

  console.log(`Serving ${protoDir} on port ${port} (Ctrl+C stops it)`);
  let toastLines = [];
  let toastUrl = null;
  if (bind === '0.0.0.0' || bind === '::') {
    const machineUrl = `http://127.0.0.1:${port}/`;
    console.log(`  This machine: ${machineUrl}`);
    const addresses = isWindows ? windowsLanAddresses() : nodeLanAddresses();
    for (const entry of addresses) {
      const lanUrl = `http://${entry.address}:${port}/`;
      console.log(`  Phone/tablet: ${lanUrl} (${entry.name})`);
      if (toastLines.length < 2) toastLines.push(`Phone/tablet: ${lanUrl}`);
      if (!toastUrl) toastUrl = lanUrl;
    }
    if (addresses.length === 0) {
      console.log('  Phone/tablet: no LAN address found; connect this machine to Wi-Fi or Ethernet');
      toastLines = [`This machine: ${machineUrl}`];
      toastUrl = machineUrl;
    }
  } else if (bind === '127.0.0.1' || bind === 'localhost') {
    const machineUrl = `http://127.0.0.1:${port}/`;
    console.log(`  This machine: ${machineUrl}`);
    console.log('  Phone/tablet: not exposed; rerun with BIND=0.0.0.0 (task proto:serve BIND=0.0.0.0)');
    toastLines = [`This PC only: ${machineUrl}`, 'Rerun with BIND=0.0.0.0 for phone/tablet'];
    toastUrl = machineUrl;
  } else {
    const directUrl = endpoint(bind, port);
    console.log(`  This machine / phone / tablet: ${directUrl}`);
    toastLines = [`Open: ${directUrl}`];
    toastUrl = directUrl;
  }

  if (isWindows) {
    try {
      sendWindowsToast(opts.title, toastLines, toastUrl);
      console.log('  Toast: sent (KDE Connect forwards it to the phone)');
    } catch (error) {
      console.log(`  Toast: not sent (${error.message})`);
    }
  }

  const python = findPython();
  if (!python) fail('python is not on PATH; install Python 3 to serve the prototype.');

  const child = spawn(python, ['-m', 'http.server', String(port), '--bind', bind], { cwd: protoDir, stdio: 'inherit' });
  child.on('error', (error) => {
    console.error(`Failed to start ${python}: ${error.message}`);
    process.exit(1);
  });
  child.on('exit', (code, signal) => {
    process.exit(code ?? (signal ? 1 : 0));
  });
}

main().catch((error) => {
  console.error(error && error.message ? error.message : String(error));
  process.exit(1);
});
