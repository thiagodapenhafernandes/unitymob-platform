import { test } from 'node:test'
import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'

const source = readFileSync('app/javascript/controllers/bulk_publish_controller.js', 'utf8')
  .replace('import { Controller } from "@hotwired/stimulus"', 'class Controller {}')
const { default: BulkPublish } = await import(`data:text/javascript;base64,${Buffer.from(source).toString('base64')}`)

for (const allFiltered of [false, true]) {
  test(`abrir ficha preserva seleção e parâmetros de divulgação/compartilhamento (todos filtrados: ${allFiltered})`, () => {
    const controller = new BulkPublish()
    controller.itemTargets = ['10', '20', '30'].map((id, index) => ({ checked: index < 2, dataset: { id } }))
    controller._selectAllFiltered = allFiltered
    controller.filtersJsonValue = JSON.stringify({ cidade: ['Itajaí'], ownership: 'all' })
    const before = new FormData()
    controller.appendBulkParams(before)
    const link = { href: 'https://example.test/print?report_type=visit_sheet&full_print=1' }

    controller.prepareVisitSheet({ currentTarget: link })

    assert.deepEqual(new URL(link.href).searchParams.getAll('selected_ids[]'), ['10', '20'])
    assert.deepEqual(controller.selectedVisibleIds(), ['10', '20'])
    assert.equal(controller._selectAllFiltered, allFiltered)
    const after = new FormData()
    controller.appendBulkParams(after)
    assert.deepEqual([...after], [...before])

    controller.clearSelection()
    controller.prepareVisitSheet({ currentTarget: link })
    assert.deepEqual(new URL(link.href).searchParams.getAll('selected_ids[]'), [])
    assert.equal(new URL(link.href).searchParams.get('report_type'), 'visit_sheet')
  })
}
