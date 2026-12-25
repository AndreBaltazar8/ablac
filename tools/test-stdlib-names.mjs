// Guard the v0.2.95 entry points even in shallow checkouts. New opt-in modules
// matter only if an old entry reaches them. Run from the repository root.
import assert from 'node:assert/strict'
import { execFileSync } from 'node:child_process'
import { mkdirSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { dirname, join } from 'node:path'

const compiler = process.argv[2] || 'build/ablac'
const inventory = 'tools/stdlib-names.txt'
const entry = root => 'abla/' + root + '/entry.ab'
const short = file => file.slice(5).replace(/\/entry\.ab$/, '')

function scan(directory) {
  const text = execFileSync(compiler, ['doc', '--stdlib', directory, '--name-inventory'],
    { encoding: 'utf8', maxBuffer: 8 << 20 })
  const graph = new Map()
  let file, node
  for (const line of text.trimEnd().split('\n')) {
    const [tag, value, owner, kind, arity, params = ''] = line.split('\t')
    if (tag === 'file') {
      file = value
      node = { edges: [], names: [] }
      graph.set(file, node)
    } else if (tag === 'name') {
      const name = owner ? owner + '.' + value : value
      // Only ordinary functions overload by normalized parameter types
      // (bootstrapDeclarationsOverload). Keep multiplicity and template arity.
      const signature = (arity === '0' ? '' : '<' + arity + '>') +
        (kind === 'fun' ? '(' + params + ')' : kind)
      node.names.push({ name, signature, extension: !!owner })
    } else {
      assert(['plain', 'export', 'alias'].includes(tag), 'unsupported import in ' + file + ': ' + line)
      // The loader substitutes the real implicit members for the seed stub.
      const target = file === entry('runtime/self') && value === './members-seed.ab'
        ? 'abla/core/members.ab'
        : value.startsWith('abla/') ? value + '/entry.ab' : join(dirname(file), value)
      node.edges.push({ tag, target })
    }
  }
  return graph
}

// As in bootstrapAliasMemberModules, a declaration stops only its own
// re-export branch. Track the shortest witness for each change.
function walk(graph, root, exportsOnly = false, member) {
  const paths = new Map([[root, short(root)]])
  for (const [file, path] of paths) {
    const node = graph.get(file)
    assert(node, 'missing stdlib source ' + path)
    if (member && node.names.some(item => item.name === member)) continue
    for (const { tag, target } of node.edges) {
      if (exportsOnly && tag !== 'export') continue
      if (!paths.has(target)) paths.set(target, path + ' -> ' + short(target))
    }
  }
  return paths
}

function collect(graph, roots) {
  const rows = new Map()
  for (const root of roots) {
    const loaded = walk(graph, entry(root))
    const visible = walk(graph, entry(root), true)
    // An alias prefixes its target and that target's re-exports throughout
    // the graph. Plain imports below it can still contribute bare names.
    // Receiver-qualified extensions remain candidates under aliases.
    const prefixed = new Set()
    for (const file of loaded.keys()) {
      for (const edge of graph.get(file).edges) {
        if (edge.tag === 'alias') {
          for (const target of walk(graph, edge.target, true).keys()) prefixed.add(target)
        }
      }
    }
    const names = new Map()
    for (const [file, path] of loaded) {
      for (const { name, signature, extension } of graph.get(file).names) {
        if (!names.has(name)) names.set(name, { strict: [], loaded: [] })
        const sets = names.get(name)
        if (extension || !prefixed.has(file)) sets.loaded.push({ signature, path })
        if (visible.has(file)) {
          const via = file === entry(root) ? root : walk(graph, entry(root), true, name).get(file)
          if (via) sets.strict.push({ signature, path: via })
        }
      }
    }
    for (const [name, sets] of names) {
      for (const mode of ['strict', 'loaded']) {
        const items = sets[mode]
        if (!items.length) continue
        const row = name + ' ' + items.map(item => item.signature).sort().join(' ')
        if (!rows.has(row)) rows.set(row, new Map())
        rows.get(row).set(mode + ':' + root, items[0].path)
      }
    }
  }
  return rows
}

// Transpose the two per-root comparisons. Share a header between names
// with identical membership, so a widely imported name still costs one line.
function header(keys) {
  const groups = { strict: [], loaded: [], both: [] }
  for (const key of keys.keys()) {
    const [mode, root] = key.split(':')
    if (keys.has((mode === 'strict' ? 'loaded:' : 'strict:') + root)) {
      if (mode === 'strict') groups.both.push(root)
    } else groups[mode].push(root)
  }
  return '@' + [groups.both, groups.loaded, groups.strict].map(list => list.sort().join(' ')).join('|')
}

function read(text) {
  const rows = new Map()
  let keys
  for (const line of text.split('\n')) {
    if (!line || line.startsWith('#')) continue
    if (line.startsWith('@')) {
      keys = new Set()
      const fields = line.slice(1).split('|')
      assert.equal(fields.length, 3)
      fields.forEach((field, i) => {
        for (const root of field.split(' ').filter(Boolean)) {
          if (i !== 1) keys.add('strict:' + root)
          if (i !== 2) keys.add('loaded:' + root)
        }
      })
    } else {
      assert(!rows.has(line), 'duplicate row ' + line)
      rows.set(line, keys)
    }
  }
  return rows
}

function compare(expected, actual) {
  const errors = []
  const edits = new Map()
  function edit(action, keys, row) {
    const group = action + ' under ' + header(keys)
    if (!edits.has(group)) edits.set(group, [])
    edits.get(group).push(row)
  }
  for (const row of new Set([...actual.keys(), ...expected.keys()])) {
    const before = expected.get(row) || new Set()
    const after = actual.get(row) || new Map()
    const added = [...after.keys()].filter(key => !before.has(key))
    const removed = [...before].filter(key => !after.has(key))
    if (!added.length && !removed.length) continue
    for (const mode of ['strict', 'loaded']) {
      const key = added.filter(key => key.startsWith(mode + ':'))
        .sort((a, b) => after.get(a).split(' -> ').length - after.get(b).split(' -> ').length)[0]
      if (key) errors.push(mode + ' added via ' + after.get(key) + ' -> ' + row.split(' ')[0])
    }
    if (before.size) edit('remove', before, row)
    if (after.size) edit('add', after, row)
  }
  if (!edits.size) return ''
  for (const [group, lines] of edits) errors.push(group, ...lines.sort())
  return inventory + " changed. Adding a line means users' own functions of that name may stop compiling.\n" +
    'Prefer a new opt-in module. Only after compatibility review:\n' + errors.join('\n')
}

function mutations() {
  const dir = mkdtempSync(join(tmpdir(), 'stdlib-names-'))
  try {
    function put(root, source) {
      const path = join(dir, entry(root))
      mkdirSync(dirname(path), { recursive: true })
      writeFileSync(path, source)
    }
    put('old', 'private fun hidden(): int = 0\n')
    put('extra', 'fun <T> identity(value: T): T = value\n')
    const check = () => compare(new Map(), collect(scan(dir), ['old']))
    assert.equal(check(), '')
    put('old', 'import "abla/extra"\n')
    const leak = check()
    assert.match(leak, /loaded added via old -> extra -> identity/)
    assert.doesNotMatch(leak, /strict added/)
    assert.match(leak, /add under @\|old\|\nidentity <1>\(T\)/)
    put('old', 'import "abla/extra" as other\n')
    assert.equal(check(), '')
    put('old', 'export import "abla/extra"\n')
    assert.match(check(), /strict added via old -> extra -> identity/)
    put('old', 'fun fresh(): int = 0\n')
    const addition = check()
    assert.match(addition, /strict added via old -> fresh/)
    assert.match(addition, /add under @old\|\|\nfresh \(\)/)
    assert.match(addition, /users' own functions of that name may stop compiling/)
  } finally {
    rmSync(dir, { recursive: true, force: true })
  }
}

const baseline = readFileSync(inventory, 'utf8')
const roots = baseline.match(/^# roots (.+)$/m)[1].split(' ')
assert.equal(new Set(roots).size, 174, 'expected all the v0.2.95 entry modules')
const failure = compare(read(baseline), collect(scan('stdlib'), roots))
if (failure) {
  console.error(failure)
  process.exit(1)
}
mutations()
console.log('stdlib names: strict exports and loaded names checked for ' + roots.length + ' shipped modules')
