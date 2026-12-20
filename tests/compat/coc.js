// Exercise the shipped command with controlled Coc callbacks and no live server.
const assert = require('node:assert/strict')
const fs = require('node:fs')
const path = require('node:path')
const vm = require('node:vm')
const test = require('node:test')

test('Coc folding waits for registration, drops stale replies and releases tokens', async () => {
	let command, reply, disposed = 0, ready = false
	const doc = { attached: true, textDocument: { lineCount: 10 }, synchronize: async () => {} }
	let current = doc
	const events = []
	const api = {
		workspace: { getDocument: () => current, nvim: { lua: async code => events.push(code) } },
		languages: { hasProvider: () => ready, provideFoldingRanges: () => reply() },
		commands: { registerCommand: (name, fn) => {
			assert.equal(name, 'ufo.foldingRange')
			command = fn
		} },
		wait: async ms => { ready = ms === 500 },
		CancellationTokenSource: class { dispose() { disposed++ } },
		Disposable: { create: fn => ({ dispose: fn }) }
	}
	const extension = {}
	const entry = path.resolve(__dirname, '../../coc-extension/index.js')
	vm.runInNewContext(fs.readFileSync(entry, 'utf8'), { exports: extension, require: () => api })
	const subscriptions = []
	await extension.activate({ subscriptions })
	reply = () => [{}, { startLine: 3, endLine: 12 }, { startLine: 0, endLine: 5 },
		{ startLine: 1, endLine: 2 }, { startLine: 0, endLine: 3 }]
	assert.deepEqual((await command(1)).map(r => r.endLine), [2, 3, 5])
	reply = () => { throw new Error('server stopped') }
	await assert.rejects(command(1), /server stopped/)
	reply = () => { current = { ...doc }; return [] }
	assert.equal(await command(1), undefined)
	assert.equal(disposed, 3)
	current = undefined
	await assert.rejects(command(1), reason => reason === 'UfoFallbackException')
	await subscriptions[1].dispose()
	assert.match(events[0], /handleInitNotify/)
	assert.match(events[1], /handleDisposeNotify/)
})
