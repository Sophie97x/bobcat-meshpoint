import assert from 'node:assert/strict';
import { spawnSync } from 'node:child_process';
import { readFileSync, readdirSync } from 'node:fs';
import { runInNewContext } from 'node:vm';

function checkShell(source, label) {
  const result = spawnSync('bash', ['--noprofile', '--norc', '-n'], {
    encoding: 'utf8',
    env: { PATH: process.env.PATH },
    input: source,
  });
  if (result.error) throw result.error;
  assert.equal(result.status, 0, label + '\n' + result.stderr);
  assert.equal(result.stderr, '', label + '\n' + result.stderr);
}

const scripts = readdirSync('scripts').filter(name => name.endsWith('.sh'));
assert.ok(scripts.length, 'Expected installer shell scripts');
for (const name of scripts) {
  const path = 'scripts/' + name;
  checkShell(readFileSync(path, 'utf8'), path);
}

const page = readFileSync('index.html', 'utf8');
const script = page.match(/<script>([\s\S]*?)<\/script>/);
assert.ok(script, 'Expected the inline installer wizard');

function render(savedState) {
  const commands = [];
  const nodes = new Map();

  function element(tag) {
    return {
      set id(value) { nodes.set('#' + value, this); },
      set textContent(value) {
        if (tag === 'pre') commands.push(value);
      },
      classList: { add() {}, remove() {} },
      style: {},
      appendChild() {},
    };
  }

  for (const id of ['#dots', '#wizard', '#help', '#helpToggle']) {
    nodes.set(id, element('div'));
  }

  runInNewContext(script[1], {
    document: {
      readyState: 'complete',
      createElement: element,
      querySelector: selector => nodes.get(selector),
    },
    location: { hash: '#' + encodeURIComponent(JSON.stringify(savedState)) },
  }, { filename: 'index.html', timeout: 1000 });
  return commands;
}

const fixture = { step: 4, lat: '12.5', lon: '-45.25', key: 'ci-placeholder', offline: true };
for (const model of ['G290', 'G295']) {
  const [ssh, ...stages] = render({ ...fixture, model });
  assert.match(ssh, /^ssh root@/);
  assert.equal(stages.length, 3, model + ' should render three installer stages');
  for (const [index, stage] of stages.entries()) {
    const label = model + ' stage ' + (index + 1);
    checkShell(stage, label);
    // The shell syntax check above treats an embedded shell here-document as data.
    for (const nested of stage.matchAll(/^bash .*<<'([A-Z_]+)'\n([\s\S]*?)^\1$/gm)) {
      checkShell(nested[2], label + ' embedded ' + nested[1]);
    }
  }
}
assert.deepEqual(render({ ...fixture, model: 'G280' }), [], 'Unavailable model must not render installer commands');

const [doctor] = render({ view: 'help' });
assert.match(doctor, /MPDOC\|arch/);
checkShell(doctor, 'Wizard diagnostics');

console.log('Installer shell syntax and wizard generation passed.');
