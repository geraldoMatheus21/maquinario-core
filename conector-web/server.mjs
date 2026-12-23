// conector-web/server.mjs — servidor do conector web (Node puro, sem dependencias)
import http from 'node:http';
import crypto from 'node:crypto';
import fs from 'node:fs';
import path from 'node:path';
import { spawn, spawnSync, execFileSync } from 'node:child_process';
import { fileURLToPath } from 'node:url';

const __dirname = path.dirname(fileURLToPath(import.meta.url));
function acharRaiz() {
  if (process.env.MAQUINARIO_RAIZ) return process.env.MAQUINARIO_RAIZ;
  try {
    const sp = execFileSync('git', ['-C', __dirname, 'rev-parse', '--show-superproject-working-tree'], { encoding: 'utf8' }).trim();
    if (sp) return sp;
  } catch {}
  return path.resolve(__dirname, '../..');
}
const RAIZ = acharRaiz();
const PORTA = Number(process.env.PORT || 3000);

const TOKEN = process.env.CONECTOR_TOKEN || '';
if (!TOKEN) {
  console.error('falta CONECTOR_TOKEN — rode:  export CONECTOR_TOKEN=$(openssl rand -hex 24)');
  process.exit(1);
}

function tokenValido(candidato) {
  if (!candidato) return false;
  const a = Buffer.from(String(candidato));
  const b = Buffer.from(TOKEN);
  return a.length === b.length && crypto.timingSafeEqual(a, b);
}

function autorizado(req, url) {
  const h = req.headers['authorization'] || '';
  const m = /^Bearer\s+(.+)$/i.exec(h);
  if (m && tokenValido(m[1])) return true;
  return tokenValido(url.searchParams.get('token'));
}

function lerJson(caminho) {
  try { return JSON.parse(fs.readFileSync(caminho, 'utf8')); } catch { return null; }
}

function lerFila() {
  const dir = path.join(RAIZ, 'fila');
  let arquivos = [];
  try { arquivos = fs.readdirSync(dir).filter((f) => f.endsWith('.json')); } catch {}
  return arquivos.sort().map((f) => {
    const item = lerJson(path.join(dir, f)) || {};
    const ap = lerJson(path.join(RAIZ, 'aprovacoes', f)) || null;
    return { id: item.id, descricao: item.descricao, status: item.status, decisao: ap ? ap.decisao : null };
  });
}

function gitCommitPush(mensagem, caminhos) {
  try {
    spawnSync('git', ['-C', RAIZ, 'add', '--'].concat(caminhos || ['.']), { encoding: 'utf8' });
    const st = spawnSync('git', ['-C', RAIZ, 'status', '--porcelain'], { encoding: 'utf8' });
    if (!st.stdout.trim()) return { ok: true, nada: true };
    const cm = spawnSync('git', ['-C', RAIZ, 'commit', '-m', mensagem], { encoding: 'utf8' });
    if (cm.status !== 0) return { ok: false, erro: (cm.stderr || cm.stdout || '').trim() };
    const ps = spawnSync('git', ['-C', RAIZ, 'push'], { encoding: 'utf8' });
    if (ps.status !== 0) return { ok: false, erro: (ps.stderr || ps.stdout || '').trim() };
    return { ok: true };
  } catch (e) { return { ok: false, erro: e.message }; }
}

function responderJson(res, status, obj) {
  res.writeHead(status, { 'Content-Type': 'application/json; charset=utf-8' });
  res.end(JSON.stringify(obj));
}

function streamExecutar(req, res) {
  res.writeHead(200, {
    'Content-Type': 'text/event-stream; charset=utf-8',
    'Cache-Control': 'no-cache',
    Connection: 'keep-alive',
  });
  res.write(': conectado\n\n');

  const filho = spawn('bash', [path.join(RAIZ, '.maquinario', 'conector', 'maquinario.sh'), 'executar'], { cwd: RAIZ });
  let pendente = '';

  const enviar = (pedaco) => {
    pendente += pedaco.toString();
    const partes = pendente.split('\n');
    pendente = partes.pop();
    for (const linha of partes) res.write(`data: ${JSON.stringify(linha + '\n')}\n\n`);
  };

  filho.stdout.on('data', enviar);
  filho.stderr.on('data', enviar);

  filho.on('close', (codigo) => {
    if (pendente) res.write(`data: ${JSON.stringify(pendente)}\n\n`);
    res.write(`event: fim\ndata: ${JSON.stringify({ codigo })}\n\n`);
    res.end();
  });

  req.on('close', () => { try { filho.kill(); } catch {} });
}


function lerCorpo(req) {
  return new Promise((resolve, reject) => {
    let s = '';
    req.on('data', (c) => { s += c; if (s.length > 2000000) { reject(new Error('corpo grande demais')); req.destroy(); } });
    req.on('end', () => resolve(s));
    req.on('error', reject);
  });
}

async function receberEnvio(req, res) {
  try {
    const { descricao, script } = JSON.parse(await lerCorpo(req));
    if (!descricao || !script) return responderJson(res, 400, { erro: 'precisa de descricao e script' });

    const tmp = path.join(RAIZ, 'sandbox', `envio-${Date.now()}.sh`);
    fs.mkdirSync(path.join(RAIZ, 'sandbox'), { recursive: true });
    fs.writeFileSync(tmp, script, 'utf8');

    const r = spawnSync('bash', [path.join(RAIZ, '.maquinario', 'conector', 'maquinario.sh'), 'registrar', tmp, descricao], { cwd: RAIZ, encoding: 'utf8' });
    fs.unlinkSync(tmp);

    if (r.status !== 0) return responderJson(res, 500, { erro: (r.stderr || r.stdout || 'falha ao registrar').trim() });
    const saida = (r.stdout || '').trim();
    const gc = gitCommitPush('pedido: ' + descricao, ['fila', 'scripts']);
    return responderJson(res, 200, { ok: true, saida, commit: gc.ok ? 'ok' : gc.erro });
  } catch (e) {
    return responderJson(res, 400, { erro: e.message });
  }
}

function ghRepoListar() {
  const env = Object.assign({}, process.env);
  delete env.GITHUB_TOKEN;
  delete env.GH_TOKEN;
  const out = execFileSync('gh', ['repo', 'list', '--limit', '200', '--json', 'nameWithOwner,description,isPrivate'], { encoding: 'utf8', env });
  return JSON.parse(out);
}

async function receberProjeto(req, res) {
  try {
    const { repo } = JSON.parse(await lerCorpo(req));
    if (!repo || repo.split('/').length !== 2) return responderJson(res, 400, { erro: 'repo invalido - use owner/repo' });
    const r = spawnSync('bash', [path.join(RAIZ, 'oficina', 'adicionar.sh'), repo], { cwd: RAIZ, encoding: 'utf8' });
    if (r.status !== 0) return responderJson(res, 500, { erro: (r.stderr || r.stdout || 'falha ao adicionar').trim() });
    return responderJson(res, 200, { ok: true, saida: (r.stdout || '').trim() });
  } catch (e) {
    return responderJson(res, 400, { erro: e.message });
  }
}

async function salvarKanban(req, res) {
  try {
    const { slug, kanban } = JSON.parse(await lerCorpo(req));
    if (!slug || !/^[a-z0-9_-]+$/i.test(slug)) return responderJson(res, 400, { erro: 'slug invalido' });
    if (!kanban || typeof kanban !== 'object' || !kanban.colunas) return responderJson(res, 400, { erro: 'kanban invalido' });
    fs.writeFileSync(path.join(RAIZ, 'oficina', 'kanban', slug + '.json'), JSON.stringify(kanban, null, 2) + '\n', 'utf8');
    const gc = gitCommitPush('kanban: ' + slug, ['oficina']);
    return responderJson(res, 200, { ok: true, commit: gc.ok ? 'ok' : gc.erro });
  } catch (e) { return responderJson(res, 400, { erro: e.message }); }
}

async function arquivarProjeto(req, res) {
  try {
    const { slug, arquivado } = JSON.parse(await lerCorpo(req));
    const p = path.join(RAIZ, 'oficina', 'projetos.json');
    const arr = JSON.parse(fs.readFileSync(p, 'utf8'));
    const it = arr.find((x) => x.slug === slug);
    if (!it) return responderJson(res, 404, { erro: 'projeto nao encontrado: ' + slug });
    it.status = arquivado ? 'arquivado' : 'ativo';
    fs.writeFileSync(p, JSON.stringify(arr, null, 2) + '\n', 'utf8');
    const gc = gitCommitPush('projeto: ' + slug + (arquivado ? ' (arquivado)' : ' (ativo)'), ['oficina']);
    return responderJson(res, 200, { ok: true, commit: gc.ok ? 'ok' : gc.erro });
  } catch (e) { return responderJson(res, 400, { erro: e.message }); }
}

const servidor = http.createServer((req, res) => {
  const url = new URL(req.url, 'http://localhost');
  if (url.pathname.startsWith('/api/') && !autorizado(req, url)) {
    return responderJson(res, 401, { erro: 'nao autorizado' });
  }


  if (req.method === 'GET' && url.pathname === '/') {
    const html = fs.readFileSync(path.join(__dirname, 'index.html'));
    res.writeHead(200, { 'Content-Type': 'text/html; charset=utf-8' });
    return res.end(html);
  }
  if (req.method === 'GET' && url.pathname === '/api/fila') {
    return responderJson(res, 200, lerFila());
  }
  if (req.method === 'GET' && url.pathname === '/api/executar') {
    return streamExecutar(req, res);
  }
  if (req.method === 'POST' && url.pathname === '/api/enviar') {
    return receberEnvio(req, res);
  }
  if (req.method === 'GET' && url.pathname === '/painel') {
    const html = fs.readFileSync(path.join(__dirname, 'painel.html'));
    res.writeHead(200, { 'Content-Type': 'text/html; charset=utf-8' });
    return res.end(html);
  }
  if (req.method === 'GET' && url.pathname === '/api/projetos') {
    let dados = [];
    try { dados = JSON.parse(fs.readFileSync(path.join(RAIZ, 'oficina', 'projetos.json'), 'utf8')); } catch {}
    return responderJson(res, 200, dados);
  }
  if (req.method === 'GET' && url.pathname === '/api/kanban') {
    const slug = url.searchParams.get('p') || '';
    if (!/^[a-z0-9_-]+$/i.test(slug)) return responderJson(res, 400, { erro: 'slug invalido' });
    try {
      return responderJson(res, 200, JSON.parse(fs.readFileSync(path.join(RAIZ, 'oficina', 'kanban', slug + '.json'), 'utf8')));
    } catch (e) {
      return responderJson(res, 404, { erro: 'kanban nao encontrado: ' + slug });
    }
  }
  if (req.method === 'GET' && url.pathname === '/api/gh/repos') {
    try { return responderJson(res, 200, ghRepoListar()); }
    catch (e) { return responderJson(res, 500, { erro: 'gh repo list: ' + (e.stderr || e.message) }); }
  }
  if (req.method === 'POST' && url.pathname === '/api/projetos/adicionar') {
    return receberProjeto(req, res);
  }
  if (req.method === 'POST' && url.pathname === '/api/kanban') {
    return salvarKanban(req, res);
  }
  if (req.method === 'POST' && url.pathname === '/api/projetos/arquivar') {
    return arquivarProjeto(req, res);
  }
  responderJson(res, 404, { erro: 'rota nao encontrada' });
});

servidor.listen(PORTA, '127.0.0.1', () => {
  console.log(`conector web: http://localhost:${PORTA}`);
});
