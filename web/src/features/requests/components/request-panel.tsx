// Mochi Projects: Request panel component
// Copyright © 2026 Mochisoft OÜ
// SPDX-License-Identifier: AGPL-3.0-only
// This file is part of Mochi, licensed under the GNU AGPL v3 with the
// Mochi Application Interface Exception - see license.txt and license-exception.md.
import { useEffect, useRef, useState } from 'react'
import { useQuery, useMutation, useQueryClient } from '@tanstack/react-query'
import type { RequestData } from '@/types'
import { t } from '@lingui/core/macro'
import { Trans } from '@lingui/react/macro'
import {
  Button,
  Card,
  ConfirmDialog,
  Input,
  Switch,
  SwitchLabel,
  Textarea,
  cn,
  Tooltip,
  TooltipTrigger,
  TooltipContent,
  getAppPath,
  toast,
  getErrorMessage,
} from '@mochi/web'
import {
  ArrowRight,
  GitMerge,
  Plus,
  Trash2,
  ChevronDown,
  ChevronRight,
} from 'lucide-react'
import projectsApi from '@/api/projects'
import { diffUrl } from '@/lib/diff'
import { BranchSelect, useBranches } from './branch-select'
import { ConflictList } from './conflict-list'
import { DiffStats } from './diff-stats'
import { MergeButton } from './merge-button'
import { MergeStatus } from './merge-status'
import { RepositorySelect } from './repository-select'
import {
  requestStateBadgeStyles,
  requestStatusTextStyles,
} from './request-status-styles'

interface RequestPanelProps {
  projectId: string
  objectId: string
  requests: RequestData[]
  objectTitle?: string
  objectReadable?: string
  readOnly?: boolean
}

export function RequestPanel({
  projectId,
  objectId,
  requests,
  objectTitle = '',
  objectReadable = '',
  readOnly,
}: RequestPanelProps) {
  const [expandedId, setExpandedId] = useState<string | null>(null)
  const [deleteId, setDeleteId] = useState<string | null>(null)
  const queryClient = useQueryClient()

  const createMutation = useMutation({
    mutationFn: async () => {
      return projectsApi.createRequest(projectId, objectId, { type: 'merge' })
    },
    onSuccess: (response) => {
      queryClient.invalidateQueries({
        queryKey: ['object', projectId, objectId],
      })
      setExpandedId(response.data.id)
    },
    onError: (error) => {
      toast.error(getErrorMessage(error, t`Failed to create merge request`))
    },
  })

  const updateMutation = useMutation({
    mutationFn: async ({
      requestId,
      data,
    }: {
      requestId: string
      data: {
        repository?: string
        source?: string
        target?: string
        status?: string
        title?: string
        description?: string
        draft?: string
      }
    }) => {
      return projectsApi.updateRequest(projectId, objectId, requestId, data)
    },
    onSuccess: () => {
      queryClient.invalidateQueries({
        queryKey: ['object', projectId, objectId],
      })
    },
    onError: (error) => {
      toast.error(getErrorMessage(error, t`Failed to update merge request`))
    },
  })

  const deleteMutation = useMutation({
    mutationFn: async (requestId: string) => {
      return projectsApi.deleteRequest(projectId, objectId, requestId)
    },
    onSuccess: () => {
      queryClient.invalidateQueries({
        queryKey: ['object', projectId, objectId],
      })
      setDeleteId(null)
      setExpandedId(null)
    },
    onError: (error) => {
      toast.error(getErrorMessage(error, t`Failed to delete merge request`))
    },
  })

  const handleAdd = () => {
    createMutation.mutate()
  }

  const handleUpdate = (
    requestId: string,
    data: {
      repository?: string
      source?: string
      target?: string
      status?: string
      title?: string
      description?: string
      draft?: string
    }
  ) => {
    updateMutation.mutate({ requestId, data })
  }

  return (
    <div className='space-y-3'>
      <div className='flex items-center justify-between'>
        <div className='flex items-center gap-2 text-sm font-medium'>
          <GitMerge className='size-4' />
          <Trans>Merge requests</Trans>
        </div>
        {!readOnly && (
          <Button
            variant='outline'
            size='sm'
            className='h-7 text-xs'
            onClick={handleAdd}
            loading={createMutation.isPending}
            icon={<Plus className='size-3' />}
          >
            <Trans>Add</Trans>
          </Button>
        )}
      </div>

      {requests.length === 0 && (
        <p className='text-muted-foreground text-sm'>
          <Trans>No merge requests</Trans>
        </p>
      )}

      {requests.map((req) => (
        <RequestItem
          key={req.id}
          request={req}
          expanded={expandedId === req.id}
          onToggle={() => setExpandedId(expandedId === req.id ? null : req.id)}
          onUpdate={(data) => handleUpdate(req.id, data)}
          onMerged={() =>
            queryClient.invalidateQueries({
              queryKey: ['object', projectId, objectId],
            })
          }
          onDelete={() => setDeleteId(req.id)}
          objectTitle={objectTitle}
          objectReadable={objectReadable}
          projectId={projectId}
          readOnly={readOnly}
        />
      ))}

      <ConfirmDialog
        open={!!deleteId}
        onOpenChange={(open) => !open && setDeleteId(null)}
        title={t`Delete merge request`}
        desc={t`Are you sure you want to delete this merge request?`}
        confirmText={t`Delete`}
        icon={<Trash2 className='size-4' />}
        destructive
        isLoading={deleteMutation.isPending}
        handleConfirm={() => deleteId && deleteMutation.mutate(deleteId)}
      />
    </div>
  )
}

interface RequestItemProps {
  request: RequestData
  expanded: boolean
  onToggle: () => void
  onUpdate: (data: {
    repository?: string
    source?: string
    target?: string
    status?: string
    title?: string
    description?: string
    draft?: string
  }) => void
  /** The server recorded the request merged: read it again. */
  onMerged: () => void
  onDelete: () => void
  objectTitle: string
  objectReadable: string
  projectId: string
  readOnly?: boolean
}

function RequestItem({
  request,
  expanded,
  onToggle,
  onUpdate,
  onMerged,
  onDelete,
  objectTitle,
  objectReadable,
  projectId,
  readOnly,
}: RequestItemProps) {
  const ref = useRef<HTMLDivElement>(null)
  const isMerged = request.status === 'merged'
  const isDraft = request.draft === 1

  useEffect(() => {
    if (expanded) {
      ref.current?.scrollIntoView({ behavior: 'smooth', block: 'nearest' })
    }
  }, [expanded])

  const [title, setTitle] = useState(request.title)
  const [description, setDescription] = useState(request.description)

  // Resync the local copies when the request changes, except while the field
  // has focus, so an update landing mid-edit does not yank the text (same rule
  // as the object field editor).
  const titleFocusedRef = useRef(false)
  const descriptionFocusedRef = useRef(false)

  useEffect(() => {
    if (!titleFocusedRef.current) setTitle(request.title)
  }, [request.title])

  useEffect(() => {
    if (!descriptionFocusedRef.current) setDescription(request.description)
  }, [request.description])

  // Fetch merge check when expanded and has all fields
  const { data: mergeCheck } = useQuery({
    queryKey: [
      'merge-check',
      request.repository,
      request.source,
      request.target,
    ],
    queryFn: async () => {
      const response = await projectsApi.checkMerge(
        request.repository,
        request.source,
        request.target
      )
      return response.data
    },
    enabled:
      expanded &&
      !!request.repository &&
      !!request.source &&
      !!request.target &&
      !isMerged,
  })

  const canMerge = mergeCheck?.mergeable ?? false
  const conflicts = mergeCheck?.conflicts ?? []

  // Seed the target with the repository's default branch, which is where a
  // merge request nearly always goes. Once per repository, and never over a
  // target already chosen: the update round-trips through the server, so the
  // guard has to hold before request.target comes back changed.
  const { data: branches } = useBranches(request.repository)
  const seeded = useRef('')

  useEffect(() => {
    if (readOnly || isMerged) return
    if (!request.repository || request.target) return
    if (seeded.current === request.repository) return
    const fallback = branches?.find((branch) => branch.default)
    if (!fallback) return
    seeded.current = request.repository
    onUpdate({ target: fallback.name })
  }, [
    branches,
    request.repository,
    request.target,
    readOnly,
    isMerged,
    onUpdate,
  ])

  const handleRepoChange = (value: string) => {
    onUpdate({ repository: value, source: '', target: '' })
  }

  const handleSourceChange = (value: string) => {
    onUpdate({ source: value })
  }

  const handleTargetChange = (value: string) => {
    onUpdate({ target: value })
  }

  // The merge names its request, so the server records it merged in the same
  // call, and the request is read again. A client never sets the status
  // itself: the server refuses "merged" from anything but a merge. Where the
  // project's owner did not record it, the member's server asks it again, and
  // the request stays open until it does.
  const handleMergeComplete = (recorded: boolean) => {
    if (!recorded) {
      toast.warning(
        t`The branches were merged, but the merge request could not be marked merged yet.`
      )
    }
    onMerged()
  }

  const handleTitleBlur = () => {
    titleFocusedRef.current = false
    if (!title.trim()) {
      setTitle(request.title)
      return
    }
    if (title !== request.title) {
      onUpdate({ title })
    }
  }

  const handleDescriptionBlur = () => {
    descriptionFocusedRef.current = false
    if (description !== request.description) {
      onUpdate({ description })
    }
  }

  const handleDraftToggle = () => {
    onUpdate({ draft: isDraft ? '0' : '1' })
  }

  // Summary line for collapsed state. The arrow is the catalogue's, so a
  // right-to-left language points it the way its text reads.
  const source = request.source || '?'
  const target = request.target || '?'
  const summary = request.title
    ? request.title
    : request.repository
      ? t`${source} → ${target}`
      : t`Not configured`

  const borderColor = isMerged
    ? 'border-success/40'
    : request.repository && request.source && request.target
      ? 'border-primary/40'
      : 'border-border'

  return (
    <Card
      ref={ref}
      className={cn(
        'gap-0 overflow-hidden border-2 p-0 py-0 shadow-none',
        borderColor
      )}
    >
      {/* Header row */}
      <button
        type='button'
        onClick={onToggle}
        className='hover:bg-hover flex w-full items-center gap-2 px-3 py-2 text-start text-sm transition-colors'
      >
        {expanded ? (
          <ChevronDown className='text-muted-foreground size-3.5 shrink-0' />
        ) : (
          <ChevronRight className='text-muted-foreground size-3.5 shrink-0 rtl:rotate-180' />
        )}
        {!expanded && (
          <span className='text-muted-foreground flex-1 truncate'>
            {summary}
          </span>
        )}
        {expanded && <span className='flex-1' />}
        {isDraft && !isMerged && (
          <span className={requestStateBadgeStyles.draft}>
            <Trans>Draft</Trans>
          </span>
        )}
        {isMerged && (
          <span className={requestStateBadgeStyles.merged}>
            <Trans>Merged</Trans>
          </span>
        )}
        {!isMerged &&
          !isDraft &&
          request.repository &&
          request.source &&
          request.target && (
            <span className={requestStateBadgeStyles.open}>
              <Trans context='state'>Open</Trans>
            </span>
          )}
      </button>

      {/* Expanded content */}
      {expanded && (
        <div className='space-y-3 border-t px-3 pb-3'>
          <div className='space-y-3 pt-3'>
            {!readOnly && !isMerged && (
              <Input
                value={title}
                onChange={(e) => setTitle(e.target.value)}
                onFocus={() => {
                  titleFocusedRef.current = true
                }}
                onBlur={handleTitleBlur}
                placeholder={t`Title`}
                autoFocus={!title}
              />
            )}
            {readOnly && request.title && (
              <div className='text-sm font-medium'>{request.title}</div>
            )}

            {!readOnly && !isMerged && (
              <Textarea
                value={description}
                onChange={(e) => setDescription(e.target.value)}
                onFocus={() => {
                  descriptionFocusedRef.current = true
                }}
                onBlur={handleDescriptionBlur}
                placeholder={t`Description`}
                rows={2}
              />
            )}
            {readOnly && request.description && (
              <div className='text-muted-foreground text-sm whitespace-pre-wrap'>
                {request.description}
              </div>
            )}

            <RepositorySelect
              value={request.repository}
              name={request.name}
              onChange={handleRepoChange}
              disabled={readOnly || isMerged}
            />

            <div className='grid grid-cols-[minmax(0,1fr)_auto_minmax(0,1fr)] items-end gap-2'>
              <BranchSelect
                repositoryId={request.repository}
                value={request.source}
                onChange={handleSourceChange}
                placeholder={t`Source`}
                disabled={readOnly || isMerged}
              />
              <ArrowRight className='text-muted-foreground mb-2.5 size-4 rtl:rotate-180' />
              <BranchSelect
                repositoryId={request.repository}
                value={request.target}
                onChange={handleTargetChange}
                placeholder={t`Target`}
                disabled={readOnly || isMerged}
              />
            </div>

            {!readOnly && !isMerged && (
              <SwitchLabel
                className='text-muted-foreground'
                label={<Trans>Draft</Trans>}
              >
                <Switch checked={isDraft} onCheckedChange={handleDraftToggle} />
              </SwitchLabel>
            )}
          </div>

          {request.repository && request.source && request.target && (
            <div className='space-y-3 border-t pt-3'>
              {!isMerged && (
                <>
                  <MergeStatus
                    repositoryId={request.repository}
                    source={request.source}
                    target={request.target}
                  />

                  {conflicts.length > 0 && (
                    <ConflictList conflicts={conflicts} />
                  )}

                  <DiffStats
                    repositoryId={request.repository}
                    base={request.target}
                    head={request.source}
                    diffUrl={diffUrl(getAppPath(), projectId, request)}
                  />

                  {isDraft && (
                    <p
                      className={cn('text-sm', requestStatusTextStyles.warning)}
                    >
                      <Trans>
                        This merge request is a draft and cannot be merged.
                      </Trans>
                    </p>
                  )}

                  <div className='flex items-center gap-2'>
                    <MergeButton
                      repositoryId={request.repository}
                      source={request.source}
                      target={request.target}
                      canMerge={canMerge && !isDraft}
                      objectTitle={objectTitle}
                      objectReadable={objectReadable}
                      projectId={projectId}
                      requestId={request.id}
                      onMergeComplete={handleMergeComplete}
                      disabled={readOnly || isDraft}
                    />
                    {!readOnly && (
                      <Tooltip>
                        <TooltipTrigger asChild>
                          <Button
                            variant='ghost'
                            size='icon'
                            className='text-muted-foreground h-9 w-9 shrink-0'
                            onClick={onDelete}
                            aria-label={t`Delete merge request`}
                          >
                            <Trash2 className='size-4' />
                          </Button>
                        </TooltipTrigger>
                        <TooltipContent>{t`Delete merge request`}</TooltipContent>
                      </Tooltip>
                    )}
                  </div>
                </>
              )}

              {isMerged && (
                <div className='flex items-center justify-between'>
                  <div className='text-muted-foreground text-sm'>
                    <Trans>
                      This merge request has been merged into {request.target}.
                    </Trans>
                  </div>
                  {!readOnly && (
                    <Tooltip>
                      <TooltipTrigger asChild>
                        <Button
                          variant='ghost'
                          size='icon'
                          className='text-muted-foreground h-9 w-9 shrink-0'
                          onClick={onDelete}
                          aria-label={t`Delete merge request`}
                        >
                          <Trash2 className='size-4' />
                        </Button>
                      </TooltipTrigger>
                      <TooltipContent>{t`Delete merge request`}</TooltipContent>
                    </Tooltip>
                  )}
                </div>
              )}
            </div>
          )}

          {!readOnly &&
            !(request.repository && request.source && request.target) && (
              <div className='flex justify-end'>
                <Tooltip>
                  <TooltipTrigger asChild>
                    <Button
                      variant='ghost'
                      size='icon'
                      className='text-muted-foreground h-9 w-9 shrink-0'
                      onClick={onDelete}
                      aria-label={t`Delete merge request`}
                    >
                      <Trash2 className='size-4' />
                    </Button>
                  </TooltipTrigger>
                  <TooltipContent>{t`Delete merge request`}</TooltipContent>
                </Tooltip>
              </div>
            )}
        </div>
      )}
    </Card>
  )
}
