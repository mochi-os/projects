// Copyright © 2026 Mochisoft OÜ
// SPDX-License-Identifier: AGPL-3.0-only
// This file is part of Mochi, licensed under the GNU AGPL v3 with the
// Mochi Application Interface Exception - see license.txt and license-exception.md.
import type { ProjectClass } from '@/types'
import { i18n } from '@lingui/core'
import { I18nProvider } from '@lingui/react'
import { fireEvent, render, screen, waitFor } from '@testing-library/react'
import { describe, expect, it, vi } from 'vitest'
import { ClassSheet } from './edit-dialogs'

const classes = [{ id: 'task', name: 'Task' }] as unknown as ProjectClass[]

function show(sheet: React.ReactElement) {
  return render(<I18nProvider i18n={i18n}>{sheet}</I18nProvider>)
}

describe('ClassSheet', () => {
  // The switch shows what the class is created with: a new class is top level
  // unless the user turns it off (#825).
  it('creates a class top level, as its switch shows', async () => {
    const onCreate = vi.fn()
    show(
      <ClassSheet
        open
        onOpenChange={() => {}}
        mode='create'
        classes={classes}
        onCreate={onCreate}
      />
    )
    const switches = screen.getAllByRole('switch')
    expect(switches[0]).toHaveAttribute('aria-checked', 'true')
    fireEvent.change(screen.getByLabelText('Name'), {
      target: { value: 'Story' },
    })
    fireEvent.click(screen.getByRole('button', { name: 'Add class' }))
    await waitFor(() => expect(onCreate).toHaveBeenCalled())
    expect(onCreate.mock.calls[0][1]).toEqual([''])
  })

  it('asks before it deletes the class', async () => {
    const onDelete = vi.fn()
    show(
      <ClassSheet
        open
        onOpenChange={() => {}}
        classes={classes}
        cls={classes[0]}
        hierarchy={['']}
        fields={[]}
        onDelete={onDelete}
      />
    )
    fireEvent.pointerDown(
      screen.getByRole('button', { name: 'Open class actions' }),
      { button: 0, ctrlKey: false, pointerType: 'mouse' }
    )
    fireEvent.click(screen.getByRole('menuitem', { name: 'Delete class' }))
    expect(onDelete).not.toHaveBeenCalled()
    expect(
      await screen.findByText(
        'Are you sure you want to delete "Task"? This action cannot be undone.'
      )
    ).toBeInTheDocument()
    fireEvent.click(screen.getByRole('button', { name: 'Delete' }))
    expect(onDelete).toHaveBeenCalledTimes(1)
  })
})
