const { languages, commands, workspace, wait, CancellationTokenSource, Disposable } = require('coc.nvim')

exports.activate = async context => {
	let { logger, subscriptions } = context
	let nvim = workspace.nvim
	subscriptions.push(commands.registerCommand('ufo.foldingRange', async (bufnr, kind) => {
		let doc = workspace.getDocument(bufnr)
		if (!doc || !doc.attached) {
			await wait(50)
			doc = workspace.getDocument(bufnr)
			if (!doc) {
				return
			}
			if (!doc.attached) {
				if (doc.notAttachReason.match('coc_enabled')) {
					throw 'UfoFallbackException'
				}
				return
			}
		}
		let { textDocument } = doc

		// A server can register foldingRange after attaching. Check once more
		// before asking the Lua provider chain to try its next source.
		if (!languages.hasProvider('foldingRange', textDocument)) {
			await wait(500)
			if (!languages.hasProvider('foldingRange', textDocument)) {
				throw 'UfoFallbackException'
			}
		}
		await doc.synchronize()
		let tokenSource = new CancellationTokenSource()
		let { token } = tokenSource
		let ranges = await languages.provideFoldingRanges(textDocument, {}, token)
		if (!ranges || !ranges.length) {
			return []
		}
		ranges = ranges.filter(o => (!kind || kind == o.kind) && o.startLine < o.endLine)
			.sort((a, b) => {
				if (b.startLine == a.startLine) {
					return a.endLine - b.endLine
				} else {
					return b.startLine - a.startLine
				}
			})
		return ranges
	}))
	subscriptions.push(Disposable.create(async () => {
		await nvim.lua(`require('ufo.provider.lsp.coc').handleDisposeNotify(...)`, [])
	}))
	await nvim.lua(`require('ufo.provider.lsp.coc').handleInitNotify(...)`, [])
}
