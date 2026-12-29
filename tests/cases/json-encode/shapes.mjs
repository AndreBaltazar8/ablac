// Exercise inference on the original, explicit typing on the way back.
// Compare both texts to an independent encoding, including null elements.
import assert from 'node:assert/strict'
import {writeFileSync} from 'node:fs'
import {execFileSync} from 'node:child_process'
const [, , compiler, out] = process.argv
const classes = []
const calls = []
const expected = []
for (const [type, value] of [['int', -42], ['bool', true], ['string', 'café\n"🍊'], ['f64', 1.25]]) {
  for (const [field, sample] of [
    [type, value], [type+'?', value], [type+'?', null],
    ['array<'+type+'>', [value]], ['array<'+type+'?>', [value, null]],
    ['array<'+type+'>?', null]
  ]) {
    const name = 'Shape' + classes.length
    classes.push('class '+name+'(val field: '+field+')')
    calls.push('val x'+name+' = jsonEncodeAs('+name+'('+JSON.stringify(sample)+')).unwrap()',
      'println(x'+name+')',
      'println(jsonEncodeAs<'+name+'>(jsonDecodeAs<'+name+'>(x'+name+').unwrap()).unwrap())')
    expected.push(JSON.stringify({field: sample}), JSON.stringify({field: sample}))
  }
}
const file = out + '/shapes.ab'
writeFileSync(file, ['import "abla/io"', 'import "abla/json/records"', 'import "abla/result"',
  ...classes, 'fun main {', ...calls, '}', ''].join('\n'))
assert.equal(execFileSync(compiler, ['run', '--fast', file], {encoding: 'utf8'}), expected.join('\n')+'\n')
