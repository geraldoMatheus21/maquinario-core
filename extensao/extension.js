const vscode = require('vscode');
const cp = require('child_process');
const fs = require('fs');
const path = require('path');

function raiz() {
  const ws = vscode.workspace.workspaceFolders;
  return ws && ws.length ? ws[0].uri.fsPath : null;
}

function lerJson(p) { try { return JSON.parse(fs.readFileSync(p, 'utf8')); } catch { return null; } }

function lerFila() {
  const r = raiz(); if (!r) return [];
  const dir = path.join(r, 'fila');
  let arqs = [];
  try { arqs = fs.readdirSync(dir).filter((f) => f.endsWith('.json')).sort(); } catch { return []; }
  return arqs.map((f) => {
    const item = lerJson(path.join(dir, f)) || {};
    const ap = lerJson(path.join(r, 'aprovacoes', f));
    return Object.assign({}, item, { decisao: ap ? ap.decisao : null });
  });
}

class FilaProvider {
  constructor() {
    this._emitter = new vscode.EventEmitter();
    this.onDidChangeTreeData = this._emitter.event;
  }
  refresh() { this._emitter.fire(undefined); }
  getTreeItem(item) {
    const ti = new vscode.TreeItem(item.id, vscode.TreeItemCollapsibleState.None);
    ti.description = item.status + (item.decisao ? ' - ' + item.decisao : '');
    ti.tooltip = item.descricao || '';
    ti.contextValue = item.status;
    ti.command = { command: 'maquinario.ver', title: 'Ver script', arguments: [item] };
    const ic = { pendente: 'clock', concluido: 'pass', falhou: 'error', bloqueado: 'lock', rejeitado: 'circle-slash' }[item.status] || 'circle-outline';
    ti.iconPath = new vscode.ThemeIcon(ic);
    return ti;
  }
  getChildren(el) { return el ? [] : lerFila(); }
}

let provider;

function activate(context) {
  provider = new FilaProvider();
  context.subscriptions.push(vscode.window.registerTreeDataProvider('maquinario.fila', provider));

  const w1 = vscode.workspace.createFileSystemWatcher('**/fila/*.json');
  const w2 = vscode.workspace.createFileSystemWatcher('**/aprovacoes/*.json');
  for (const w of [w1, w2]) {
    w.onDidCreate(() => provider.refresh());
    w.onDidChange(() => provider.refresh());
    w.onDidDelete(() => provider.refresh());
    context.subscriptions.push(w);
  }

  context.subscriptions.push(vscode.commands.registerCommand('maquinario.atualizar', () => provider.refresh()));

  context.subscriptions.push(vscode.commands.registerCommand('maquinario.ver', (item) => {
    const r = raiz(); if (!r || !item) return;
    vscode.window.showTextDocument(vscode.Uri.file(path.join(r, item.script)));
  }));

  context.subscriptions.push(vscode.commands.registerCommand('maquinario.aprovar', (item) => {
    const r = raiz(); if (!r || !item) return;
    cp.execFile('bash', ['.maquinario/conector/maquinario.sh', 'aprovar', item.id], { cwd: r }, (err, so, se) => {
      if (err) vscode.window.showErrorMessage('maquinario: ' + (se || err.message));
      else vscode.window.showInformationMessage('aprovado: ' + item.id);
      provider.refresh();
    });
  }));

  context.subscriptions.push(vscode.commands.registerCommand('maquinario.executar', () => {
    const r = raiz(); if (!r) return;
    const term = vscode.window.createTerminal({ name: 'Maquinario', cwd: r });
    term.show(true);
    term.sendText('./.maquinario/conector/maquinario.sh executar');
  }));

  context.subscriptions.push(vscode.commands.registerCommand('maquinario.enviarSelecao', async () => {
    const r = raiz(); if (!r) return;
    const ed = vscode.window.activeTextEditor;
    if (!ed) return vscode.window.showWarningMessage('abra um editor com o script');
    const texto = ed.document.getText(ed.selection) || ed.document.getText();
    const desc = await vscode.window.showInputBox({ prompt: 'Descricao do script' });
    if (!desc) return;
    fs.mkdirSync(path.join(r, 'sandbox'), { recursive: true });
    const tmp = path.join(r, 'sandbox', '.envio-' + Date.now() + '.sh');
    fs.writeFileSync(tmp, texto, 'utf8');
    cp.execFile('bash', ['.maquinario/conector/maquinario.sh', 'registrar', tmp, desc], { cwd: r }, (err, so, se) => {
      try { fs.unlinkSync(tmp); } catch {}
      if (err) vscode.window.showErrorMessage('maquinario: ' + (se || err.message));
      else vscode.window.showInformationMessage('pedido criado: ' + String(so).trim());
      provider.refresh();
    });
  }));
  context.subscriptions.push(vscode.commands.registerCommand('maquinario.enviarClipboard', async () => {
    const r = raiz(); if (!r) return;
    const texto = await vscode.env.clipboard.readText();
    if (!texto || !texto.trim()) return vscode.window.showWarningMessage('clipboard vazio');
    const desc = await vscode.window.showInputBox({ prompt: 'Descricao do script' });
    if (!desc) return;
    fs.mkdirSync(path.join(r, 'sandbox'), { recursive: true });
    const tmp = path.join(r, 'sandbox', '.envio-' + Date.now() + '.sh');
    fs.writeFileSync(tmp, texto, 'utf8');
    cp.execFile('bash', ['.maquinario/conector/maquinario.sh', 'registrar', tmp, desc], { cwd: r }, (err, so, se) => {
      try { fs.unlinkSync(tmp); } catch {}
      if (err) vscode.window.showErrorMessage('maquinario: ' + (se || err.message));
      else vscode.window.showInformationMessage('pedido criado: ' + String(so).trim());
      provider.refresh();
    });
  }));
}

function deactivate() {}
module.exports = { activate, deactivate };
