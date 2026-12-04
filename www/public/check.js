const checks = [
  { id: 'wasm', run: () => typeof WebAssembly === 'object' },
  {
    id: 'webgl2',
    run: () => {
      const canvas = document.createElement('canvas');
      return Boolean(canvas.getContext && canvas.getContext('webgl2'));
    },
  },
  { id: 'workers', run: () => typeof Worker === 'function' },
  { id: 'sab', run: () => typeof SharedArrayBuffer === 'function' },
  { id: 'isolated', run: () => globalThis.crossOriginIsolated === true },
  { id: 'serial', run: () => 'serial' in navigator },
  { id: 'usb', run: () => 'usb' in navigator },
  { id: 'hid', run: () => 'hid' in navigator },
  { id: 'idb', run: () => 'indexedDB' in globalThis },
  { id: 'bigint', run: () => typeof BigInt === 'function' },
  { id: 'secure', run: () => globalThis.isSecureContext === true },
];

const button = document.getElementById('run-check');
const summary = document.getElementById('check-summary');
const rows = new Map(
  Array.from(document.querySelectorAll('[data-check]')).map((row) => [
    row.getAttribute('data-check'),
    row,
  ]),
);

function setResult(id, available) {
  const row = rows.get(id);
  if (!row) return;
  const state = row.querySelector('.check__state');
  if (!state) return;
  row.setAttribute('data-status', available ? 'ok' : 'no');
  state.textContent = available ? 'available' : 'unavailable';
}

function runChecks() {
  let available = 0;
  for (const check of checks) {
    let result = false;
    try {
      result = check.run() === true;
    } catch {
      result = false;
    }
    setResult(check.id, result);
    if (result) available += 1;
  }
  if (summary) {
    summary.textContent = `${available} of ${checks.length} interfaces available.`;
  }
  if (button) {
    button.textContent = 'Check again';
  }
}

if (button) {
  button.addEventListener('click', runChecks);
}
