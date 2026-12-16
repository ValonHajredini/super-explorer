// Super Explorer's side of the terminal page. xterm.js draws; the app owns the shell, the clipboard and the keys that are its own.
// Nothing here reads or writes a clipboard: a program in the terminal has no way to one (xterm.js has no OSC 52 without its
// clipboard add-on, which is not loaded), and copy / paste are asked of the app.
'use strict';
(() => {
  const host = window.chrome.webview;
  const post = message => host.postMessage(message);
  let appChords = [];
  let reportScreen = false;
  let replaying = false;
  let screenTimer = 0;

  const term = new Terminal({
    allowProposedApi: true,
    fontFamily: '"Cascadia Mono", Consolas, monospace',
    fontSize: 13,
    scrollback: 10000,
    cursorBlink: true,
    windowsPty: { backend: 'conpty', buildNumber: 19041 },
    // a link a program prints does nothing: no navigation, no window
    linkHandler: { activate: () => {} },
  });
  const fit = new FitAddon.FitAddon();
  term.loadAddon(fit);
  term.loadAddon(new Unicode11Addon.Unicode11Addon());
  term.unicode.activeVersion = '11';
  term.open(document.getElementById('term'));

  const decode = base64 => Uint8Array.from(atob(base64), c => c.charCodeAt(0));

  function screen() {
    const buffer = term.buffer.active;
    const lines = [];
    const first = Math.max(0, buffer.length - 300);
    for (let i = first; i < buffer.length; i++) {
      const line = buffer.getLine(i);
      const text = line.translateToString(true);
      if (line.isWrapped && lines.length) lines[lines.length - 1] += text;
      else lines.push(text);
    }
    while (lines.length && !lines[lines.length - 1]) lines.pop();
    return lines.join('\n');
  }

  function changed() {
    if (!reportScreen || screenTimer) return;
    screenTimer = setTimeout(() => {
      screenTimer = 0;
      post({ type: 'screen', text: screen(), columns: term.cols, rows: term.rows });
    }, 30);
  }

  // the line being entered, for the question before a busy terminal is closed: from where the typing began to Enter
  let lineStart = null;
  const enteredLine = () => {
    const buffer = term.buffer.active;
    const end = buffer.baseY + buffer.cursorY;
    let text = '';
    for (let row = lineStart.row; row <= end; row++) {
      const line = buffer.getLine(row);
      if (line) text += line.translateToString(true, row === lineStart.row ? lineStart.column : 0);
    }
    return text.trim();
  };
  const sendData = data => {
    if (replaying) return;
    if (data[0] !== '\x1b') {
      const buffer = term.buffer.active;
      if (!lineStart) lineStart = { row: buffer.baseY + buffer.cursorY, column: buffer.cursorX };
      if (data.includes('\r')) {
        const text = data.length > 1 ? data.split('\r')[0] : enteredLine();
        post({ type: 'command', text });
        lineStart = null;
      }
    }
    post({ type: 'data', data });
  };
  term.onData(sendData);
  term.onBinary(sendData);
  term.onResize(size => { post({ type: 'resize', columns: size.cols, rows: size.rows }); changed(); });
  term.onWriteParsed(changed);
  term.onSelectionChange(() => post({ type: 'selection', text: term.getSelection() }));
  // the shell's mark: a private code with the shell's secret, checked by the app
  term.parser.registerOscHandler(6973, payload => { lineStart = null; if (!replaying) post({ type: 'mark', payload }); return true; });

  // the keys that are not the shell's
  function chordOf(e) {
    let key = e.key.toLowerCase();
    if (e.code === 'Backquote') key = '`';
    else if (/^Digit\d$/.test(e.code)) key = e.code.slice(5);
    else if (/^Key[A-Z]$/.test(e.code) && (e.ctrlKey || e.altKey)) key = e.code.slice(3).toLowerCase();
    else if (key.startsWith('arrow')) key = key.slice(5);
    const parts = [];
    if (e.ctrlKey) parts.push('ctrl');
    if (e.altKey) parts.push('alt');
    if (e.shiftKey) parts.push('shift');
    parts.push(key);
    return parts.join('+');
  }

  term.attachCustomKeyEventHandler(e => {
    // a character sent as such (the emoji panel, remote and on-screen keyboards: VK_PACKET): Chromium can name every such key
    // press after the first one, so the character is taken from the key press event that follows, which is right
    if (e.type === 'keydown' && e.keyCode === 231) return false;
    if (e.type !== 'keydown' || e.getModifierState('AltGraph')) return true;
    const chord = chordOf(e);
    const take = message => { e.preventDefault(); e.stopPropagation(); post(message); return false; };
    // as in Windows Terminal: Ctrl+C copies a selection and is the interrupt without one
    if (chord === 'ctrl+shift+c' || chord === 'ctrl+insert') return take({ type: 'copy' });
    if (chord === 'ctrl+c' && term.hasSelection()) return take({ type: 'copy', clear: true });
    if (chord === 'ctrl+v' || chord === 'ctrl+shift+v' || chord === 'shift+insert') return take({ type: 'paste' });
    if (chord === 'ctrl+shift+a') { e.preventDefault(); term.selectAll(); return false; }
    if (chord === 'ctrl+shift+k') return take({ type: 'clear' });
    if (appChords.includes(chord)) return take({ type: 'key', chord });
    return true;
  });

  // the browser's own clipboard events never happen
  for (const name of ['copy', 'cut', 'paste'])
    document.addEventListener(name, e => { e.preventDefault(); e.stopPropagation(); }, true);
  // right click as in Windows Terminal: copy the selection, else paste
  document.addEventListener('contextmenu', e => {
    e.preventDefault();
    post(term.hasSelection() ? { type: 'copy', clear: true } : { type: 'paste' });
  });
  // files dropped from another program: their paths are the app's to read
  document.addEventListener('dragover', e => { e.preventDefault(); e.dataTransfer.dropEffect = 'copy'; });
  document.addEventListener('drop', e => {
    e.preventDefault();
    const files = Array.from(e.dataTransfer.files || []);
    if (files.length && host.postMessageWithAdditionalObjects) host.postMessageWithAdditionalObjects({ type: 'drop' }, files);
  });

  host.addEventListener('message', event => {
    const m = event.data;
    switch (m.type) {
      case 'init':
        appChords = m.appChords;
        reportScreen = m.reportScreen;
        break;
      case 'output':
        term.write(decode(m.data), () => post({ type: 'ack', bytes: m.bytes }));
        break;
      case 'replay':
        // what the shell printed before this page was made: drawn again, answered to nobody
        replaying = true;
        term.write(decode(m.data), () => { replaying = false; });
        break;
      case 'theme':
        term.options.theme = m.theme;
        document.body.style.background = m.theme.background;
        break;
      case 'paste': term.paste(m.text); break;
      case 'focus': term.focus(); break;
      case 'clearSelection': term.clearSelection(); break;
      case 'clear': term.clear(); changed(); break;
      case 'selectAll': term.selectAll(); break;
    }
  });

  let fitTimer = 0;
  const refit = () => { try { fit.fit(); } catch { /* not laid out yet */ } };
  new ResizeObserver(() => { clearTimeout(fitTimer); fitTimer = setTimeout(refit, 30); }).observe(document.getElementById('term'));
  refit();
  post({ type: 'ready', columns: term.cols, rows: term.rows });
  changed();
})();

