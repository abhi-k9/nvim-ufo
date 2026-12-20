const { languages, commands, workspace, wait, CancellationTokenSource, Disposable } = require('coc.nvim')

async function foldingRange(bufnr, kind) {
	let doc = workspace.getDocument(bufnr)
	if (!doc || !doc.attached) {
		await wait(50)
		doc = workspace.getDocument(bufnr)
		if (!doc || !doc.attached) {
			throw 'UfoFallbackException'
		}
	}

	// A server may register folding after attachment. The document can also
	// disappear or be replaced at the same buffer number while we wait.
	const current = () => doc.attached && workspace.getDocument(bufnr) === doc
	if (!languages.hasProvider('foldingRange', doc.textDocument)) {
		await wait(500)
		if (!current() || !languages.hasProvider('foldingRange', doc.textDocument)) {
			throw 'UfoFallbackException'
		}
	}
	await doc.synchronize()
	if (!current()) return

	const source = new CancellationTokenSource()
	try {
		const ranges = await languages.provideFoldingRanges(doc.textDocument, {}, source.token)
		if (!current()) return
		if (!ranges) return []
		return ranges.filter(r => r && (!kind || kind === r.kind)
			&& Number.isInteger(r.startLine) && Number.isInteger(r.endLine)
			&& r.startLine >= 0 && r.startLine < r.endLine && r.endLine < doc.textDocument.lineCount)
			.sort((a, b) => b.startLine - a.startLine || a.endLine - b.endLine)
	} finally {
		source.dispose()
	}
}

exports.activate = async context => {
	context.subscriptions.push(commands.registerCommand('ufo.foldingRange', foldingRange))
	context.subscriptions.push(Disposable.create(async () => {
		await workspace.nvim.lua("require('ufo.provider.lsp.coc').handleDisposeNotify()", [])
	}))
	await workspace.nvim.lua("require('ufo.provider.lsp.coc').handleInitNotify()", [])
}
