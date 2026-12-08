'use strict';
// 当 github.com:443 被 reset 时的兜底：用 GitHub REST API 直接提交（api.github.com 可用）
const fs = require('fs');
const path = require('path');
const { execFileSync } = require('child_process');

const REPO = process.env.REPO || '3128194922/hok-minimap';
const BRANCH = process.env.BRANCH || 'main';
const TOKEN = (process.env.GITHUB_TOKEN || fs.readFileSync('C:/APP/HermesDocs/secrets/github.token', 'utf8')).trim();
const MSG = process.argv.slice(2).join(' ') || 'chore: sync';

const API = 'https://api.github.com';
const H = {
  Authorization: `Bearer ${TOKEN}`,
  Accept: 'application/vnd.github+json',
  'User-Agent': 'hok-minimap-push',
  'Content-Type': 'application/json',
};

async function req(method, p, body) {
  const r = await fetch(API + p, { method, headers: H, body: body ? JSON.stringify(body) : undefined });
  const text = await r.text();
  if (!r.ok) throw new Error(`${method} ${p} -> ${r.status} ${text.slice(0, 300)}`);
  return text ? JSON.parse(text) : {};
}

function sh(args) { return execFileSync('git', args, { cwd: path.resolve(__dirname, '..'), encoding: 'utf8' }).trim(); }

(async () => {
  const root = path.resolve(__dirname, '..');
  const files = sh(['ls-files']).split(/\r?\n/).filter(Boolean);
  console.log('local files:', files.length);

  const ref = await req('GET', `/repos/${REPO}/git/ref/heads/${BRANCH}`);
  const parent = ref.object.sha;
  const parentCommit = await req('GET', `/repos/${REPO}/git/commits/${parent}`);
  const remoteTree = await req('GET', `/repos/${REPO}/git/trees/${parentCommit.tree.sha}?recursive=1`);
  const remoteMap = new Map((remoteTree.tree || []).filter(x => x.type === 'blob').map(x => [x.path, x.sha]));

  const tree = [];
  let uploaded = 0, reused = 0;
  for (const f of files) {
    const abs = path.join(root, f);
    const localSha = sh(['hash-object', '--', f]);
    if (remoteMap.get(f) === localSha) { tree.push({ path: f, mode: '100644', type: 'blob', sha: localSha }); reused++; continue; }
    const buf = fs.readFileSync(abs);
    const blob = await req('POST', `/repos/${REPO}/git/blobs`, { content: buf.toString('base64'), encoding: 'base64' });
    tree.push({ path: f, mode: '100644', type: 'blob', sha: blob.sha });
    uploaded++;
    process.stdout.write(`  + ${f} (${buf.length}B)\n`);
  }
  console.log(`blobs: uploaded=${uploaded} reused=${reused}`);

  const newTree = await req('POST', `/repos/${REPO}/git/trees`, { tree });
  const commit = await req('POST', `/repos/${REPO}/git/commits`, {
    message: MSG, tree: newTree.sha, parents: [parent],
  });
  await req('PATCH', `/repos/${REPO}/git/refs/heads/${BRANCH}`, { sha: commit.sha, force: true });
  console.log('pushed commit', commit.sha.slice(0, 7), 'tree', newTree.sha.slice(0, 7));

  // 校验：远端树与本地逐文件 sha 对比
  const after = await req('GET', `/repos/${REPO}/git/trees/${newTree.sha}?recursive=1`);
  const afterMap = new Map((after.tree || []).filter(x => x.type === 'blob').map(x => [x.path, x.sha]));
  let mismatch = 0;
  for (const f of files) {
    const localSha = sh(['hash-object', '--', f]);
    if (afterMap.get(f) !== localSha) { mismatch++; console.log('  MISMATCH', f); }
  }
  const extra = [...afterMap.keys()].filter(p => !files.includes(p));
  console.log(`verify: files=${afterMap.size} mismatch=${mismatch} extra=${extra.length}`);
  if (mismatch || extra.length) process.exitCode = 2;
})().catch(e => { console.error('PUSH FAILED', e.message); process.exit(1); });
