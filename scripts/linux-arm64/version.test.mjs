import assert from 'node:assert/strict'
import { spawnSync } from 'node:child_process'
import { mkdirSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { dirname, join } from 'node:path'
import { afterEach, beforeEach, test } from 'node:test'
import { fileURLToPath } from 'node:url'

const SCRIPT = fileURLToPath(new URL('./version.mjs', import.meta.url))

const APP_CARGO = `[package]
name = "Jan"
version = "0.8.5"
rust-version = "1.88"

[dependencies]
version = "9.9.9"
tauri = { version = "2.8.5" }

[dependencies.serde]
version = "1.0"
`
const CLI_CARGO = '[package]\nname = "jan-cli"\nversion = "0.8.5"\n'

let jan

function put(file, text) {
  mkdirSync(dirname(join(jan, file)), { recursive: true })
  writeFileSync(join(jan, file), text)
}
const read = (file) => readFileSync(join(jan, file), 'utf8')
const run = (...args) =>
  spawnSync(process.execPath, [SCRIPT, ...args], { encoding: 'utf8' })

beforeEach(() => {
  jan = mkdtempSync(join(tmpdir(), 'jan-version-'))
  put(
    'src-tauri/tauri.conf.json',
    JSON.stringify({ productName: 'Jan', version: '0.8.5', bundle: { active: true } })
  )
  put('web-app/package.json', JSON.stringify({ name: 'web', version: '0.7.6' }))
  put('src-tauri/Cargo.toml', APP_CARGO)
  put('src-tauri/jan-cli/Cargo.toml', CLI_CARGO)
})
afterEach(() => rmSync(jan, { recursive: true, force: true }))

test('a tag build takes its version from the tag, not from the source', () => {
  for (const [tag, version] of [
    ['v0.8.8', '0.8.8'],
    ['v0.10.0', '0.10.0'],
    ['v0.5.11-rc2-beta', '0.5.11-rc2-beta'],
    ['v1.0.0-rc.1', '1.0.0-rc.1'],
  ]) {
    const result = run('resolve', tag, jan)
    assert.equal(result.status, 0, result.stderr)
    assert.equal(result.stdout, `${version}\n`)
    assert.equal(run('check', tag).status, 0)
  }
})

test('a main build keeps the version in the source', () => {
  assert.equal(run('check', 'main').status, 0)
  assert.equal(run('resolve', 'main', jan).stdout, '0.8.5\n')
})

test('a main build is refused when the source has no usable version', () => {
  put('src-tauri/tauri.conf.json', '{"version": "../package.json"}')
  const result = run('resolve', 'main', jan)
  assert.equal(result.status, 1)
  assert.equal(result.stdout, '')
})

test('malformed tags are refused', () => {
  for (const tag of [
    '',
    'v',
    '0.8.8',
    'V0.8.8',
    'v0.8',
    'v0.8.8.1',
    'v0.08.8',
    'v0.8.8-',
    'v0.8.8-rc..1',
    'v0.8.8-01',
    'v0.8.8+build',
    'v0.8.8 ',
    'v0.8.8\n',
    'v0.8.8\nlayout=x',
    'v0.8.8;id',
    'v0.8.8-$(id)',
    'v0.8.8/../main',
    'dev',
    'Main',
    'main ',
  ]) {
    assert.equal(run('check', tag).status, 1, JSON.stringify(tag))
    const result = run('resolve', tag, jan)
    assert.equal(result.status, 1, JSON.stringify(tag))
    assert.equal(result.stdout, '', JSON.stringify(tag))
    assert.equal(result.stderr.trim().split('\n').length, 1, JSON.stringify(tag))
  }
})

test('stamp writes the version everywhere the build reads it, and nowhere else', () => {
  const result = run('stamp', '0.8.8', jan)
  assert.equal(result.status, 0, result.stderr)
  assert.deepEqual(JSON.parse(read('src-tauri/tauri.conf.json')), {
    productName: 'Jan',
    version: '0.8.8',
    bundle: { active: true },
  })
  assert.equal(JSON.parse(read('web-app/package.json')).version, '0.8.8')
  assert.equal(
    read('src-tauri/Cargo.toml'),
    APP_CARGO.replace('version = "0.8.5"', 'version = "0.8.8"')
  )
  assert.equal(read('src-tauri/jan-cli/Cargo.toml'), CLI_CARGO.replace('0.8.5', '0.8.8'))
})

test('stamp accepts a release without a separate CLI crate', () => {
  rmSync(join(jan, 'src-tauri/jan-cli'), { recursive: true })
  assert.equal(run('stamp', '0.8.8', jan).status, 0)
})

test('stamp changes nothing when one file has no version to set', () => {
  const before = read('src-tauri/tauri.conf.json')
  put('src-tauri/Cargo.toml', '[package]\nversion.workspace = true\n')
  assert.equal(run('stamp', '0.8.8', jan).status, 1)
  assert.equal(read('src-tauri/tauri.conf.json'), before)
})

test('stamp refuses a malformed version', () => {
  const before = read('src-tauri/Cargo.toml')
  assert.equal(run('stamp', '0.8.8"\nx = "1', jan).status, 1)
  assert.equal(read('src-tauri/Cargo.toml'), before)
})
