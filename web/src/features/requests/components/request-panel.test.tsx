// Copyright © 2026 Mochisoft OÜ
// SPDX-License-Identifier: AGPL-3.0-only
// This file is part of Mochi, licensed under the GNU AGPL v3 with the
// Mochi Application Interface Exception - see license.txt and license-exception.md.
import {
  fireEvent,
  render,
  screen,
  waitFor,
  within,
} from '@/test/test-utils'
import { describe, it, expect, vi, beforeEach } from 'vitest'
import { i18n, type MessageDescriptor } from '@lingui/core'
import projectsApi from '@/api/projects'
import { RequestPanel } from './request-panel'
import type { RequestData } from '@/types'

const toastWarning = vi.hoisted(() => vi.fn())
vi.mock('@mochi/web', async (importOriginal) => {
  const web = await importOriginal<typeof import('@mochi/web')>()
  return { ...web, toast: { ...web.toast, warning: toastWarning } }
})

vi.mock('@/api/projects', () => ({
  default: {
    getRepositoryBranches: vi.fn(),
    updateRequest: vi.fn(),
    createRequest: vi.fn(),
    deleteRequest: vi.fn(),
    checkMerge: vi.fn(),
    getDiff: vi.fn(),
    merge: vi.fn(),
    listRepositories: vi.fn(),
  },
}))

function request(fields: Partial<RequestData> = {}): RequestData {
  return {
    id: 'request1',
    object: 'object1',
    type: 'merge',
    repository: 'flagged',
    source: '',
    target: '',
    status: 'open',
    title: 'A merge request',
    description: '',
    draft: 0,
    created: 0,
    updated: 0,
    ...fields,
  }
}

function panel(requests: RequestData[], readOnly = false) {
  return (
    <RequestPanel
      projectId='project1'
      objectId='object1'
      requests={requests}
      readOnly={readOnly}
    />
  )
}

// The seed the assertions wait on. Every negative case renders this alongside
// the case under test, so "nothing was written" is measured after the effect
// has had its chance rather than before the branches have even arrived.
const seeds = request({ id: 'seeds', repository: 'flagged' })

function seeded() {
  return expect(projectsApi.updateRequest).toHaveBeenCalledWith(
    'project1',
    'object1',
    'seeds',
    { target: 'trunk' }
  )
}

describe('RequestPanel target seeding', () => {
  beforeEach(() => {
    vi.clearAllMocks()
    vi.mocked(projectsApi.updateRequest).mockResolvedValue({ data: request() })
    // 'flagged' answers as a current repositories release does; 'unflagged'
    // as one that predates the default flag.
    vi.mocked(projectsApi.getRepositoryBranches).mockImplementation(
      async (repositoryId: string) => ({
        data: {
          branches: [
            { name: 'feature', sha: 'a'.repeat(40) },
            {
              name: 'trunk',
              sha: 'b'.repeat(40),
              ...(repositoryId === 'flagged' && { default: true }),
            },
          ],
        },
      })
    )
  })

  it("seeds an empty target with the repository's default branch", async () => {
    render(panel([request()]))
    await waitFor(() =>
      expect(projectsApi.updateRequest).toHaveBeenCalledWith(
        'project1',
        'object1',
        'request1',
        { target: 'trunk' }
      )
    )
    // The flagged branch, not the alphabetically first one, and written once.
    expect(projectsApi.updateRequest).toHaveBeenCalledTimes(1)
  })

  it('leaves a target the user already chose alone', async () => {
    render(panel([request({ target: 'feature' }), seeds]))
    await waitFor(seeded)
    expect(projectsApi.updateRequest).not.toHaveBeenCalledWith(
      'project1',
      'object1',
      'request1',
      expect.anything()
    )
  })

  it('seeds nothing when no branch is flagged, as an older repositories release answers', async () => {
    render(panel([request({ repository: 'unflagged' }), seeds]))
    await waitFor(seeded)
    expect(projectsApi.updateRequest).not.toHaveBeenCalledWith(
      'project1',
      'object1',
      'request1',
      expect.anything()
    )
  })

  it('writes nothing to a request it may not edit', async () => {
    render(
      <>
        {panel([request()], true)}
        {panel([seeds])}
      </>
    )
    await waitFor(seeded)
    expect(projectsApi.updateRequest).not.toHaveBeenCalledWith(
      'project1',
      'object1',
      'request1',
      expect.anything()
    )
  })
})

// A member who does not hold the request's repository does not list it, so
// the request's own copy of its name says what it names.
describe('RequestPanel repository name', () => {
  beforeEach(() => {
    vi.clearAllMocks()
    Element.prototype.scrollIntoView = vi.fn()
    vi.mocked(projectsApi.getRepositoryBranches).mockResolvedValue({
      data: { branches: [] },
    } as never)
    vi.mocked(projectsApi.listRepositories).mockResolvedValue({
      data: { repositories: [] },
    } as never)
  })

  it('names a repository the viewer does not hold from the request', async () => {
    render(
      panel(
        [request({ repository: 'theirs', name: 'Their repository' })],
        true
      )
    )
    fireEvent.click(await screen.findByText('A merge request'))
    expect(await screen.findByText('Their repository')).toBeInTheDocument()
  })
})

// The branches and the arrow between them are one message, so a right-to-left
// catalogue can write the arrow pointing the way its text reads.
describe('RequestPanel summary', () => {
  beforeEach(() => {
    vi.clearAllMocks()
    vi.mocked(projectsApi.getRepositoryBranches).mockResolvedValue({
      data: { branches: [] },
    } as never)
  })

  it('asks for the untitled summary as one message', async () => {
    const original = i18n._.bind(i18n)
    const asked: string[] = []
    // t`` hands Lingui a descriptor, {id, message, values}.
    const spy = vi.spyOn(i18n, '_').mockImplementation((...args: unknown[]) => {
      const [descriptor] = args as [MessageDescriptor | string]
      const message =
        typeof descriptor === 'object' ? descriptor.message : undefined
      if (typeof descriptor === 'object' && message?.includes('→')) {
        asked.push(message)
        return original({ ...descriptor, message: message.replace('→', '←') })
      }
      return original(...(args as [string]))
    })
    try {
      render(
        panel(
          [request({ title: '', source: 'feature', target: 'trunk' })],
          true
        )
      )
      expect(await screen.findByText('feature ← trunk')).toBeInTheDocument()
      expect(asked).toContain('{source} → {target}')
    } finally {
      spy.mockRestore()
    }
  })
})

// The merge names its request, and the server records it merged in the same
// call; the client never records it itself.
describe('RequestPanel merging', () => {
  const ready = request({ source: 'feature', target: 'trunk' })

  beforeEach(() => {
    vi.clearAllMocks()
    // An expanded request scrolls itself into view, which jsdom lacks.
    Element.prototype.scrollIntoView = vi.fn()
    vi.mocked(projectsApi.updateRequest).mockResolvedValue({ data: ready })
    vi.mocked(projectsApi.getRepositoryBranches).mockResolvedValue({
      data: { branches: [] },
    } as never)
    vi.mocked(projectsApi.listRepositories).mockResolvedValue({
      data: { repositories: [] },
    } as never)
    vi.mocked(projectsApi.getDiff).mockResolvedValue({ data: '' })
    vi.mocked(projectsApi.checkMerge).mockResolvedValue({
      data: { mergeable: true, conflicts: [], ahead: 1, behind: 0 },
    })
  })

  async function merge() {
    fireEvent.click(await screen.findByText('A merge request'))
    const button = await screen.findByRole('button', { name: 'Merge commit' })
    await waitFor(() => expect(button).toBeEnabled())
    fireEvent.click(button)
    const dialog = await screen.findByRole('dialog')
    fireEvent.click(within(dialog).getByRole('button', { name: 'Merge commit' }))
    await waitFor(() => expect(projectsApi.merge).toHaveBeenCalled())
  }

  it('records the request merged in the merge itself', async () => {
    vi.mocked(projectsApi.merge).mockResolvedValue({
      data: { success: true, commit: 'c', message: 'm', recorded: true },
    })
    render(panel([ready]))
    await merge()
    expect(vi.mocked(projectsApi.merge).mock.calls[0][6]).toBe('request1')
    await screen.findByText('Merged successfully')
    expect(projectsApi.updateRequest).not.toHaveBeenCalled()
    expect(toastWarning).not.toHaveBeenCalled()
  })

  it('never sets the status itself, even when the answer does not say it recorded it', async () => {
    vi.mocked(projectsApi.merge).mockResolvedValue({
      data: { success: true, commit: 'c', message: 'm' },
    })
    render(panel([ready]))
    await merge()
    await screen.findByText('Merged successfully')
    // A status update naming "merged" is one the server refuses: only the
    // merge records it.
    expect(projectsApi.updateRequest).not.toHaveBeenCalled()
    // The user is told the request is not yet marked merged, where the
    // panel said nothing and the request stayed open with no word why.
    expect(toastWarning).toHaveBeenCalledWith(
      'The branches were merged, but the merge request could not be marked merged yet.'
    )
  })

  it('says the branches did not merge when the answer says they conflicted', async () => {
    vi.mocked(projectsApi.merge).mockResolvedValue({
      data: {
        success: false,
        commit: '',
        message: '',
        conflicts: ['src/main.go'],
        recorded: false,
      },
    })
    render(panel([ready]))
    await merge()
    await screen.findByText('The branches could not be merged.')
    expect(screen.getByText('src/main.go')).toBeInTheDocument()
    expect(screen.queryByText('Merged successfully')).not.toBeInTheDocument()
    expect(toastWarning).not.toHaveBeenCalled()
  })
})
