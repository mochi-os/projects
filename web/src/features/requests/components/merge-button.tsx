// Mochi Projects: Merge button component
// Copyright © 2026 Mochisoft OÜ
// SPDX-License-Identifier: AGPL-3.0-only
// This file is part of Mochi, licensed under the GNU AGPL v3 with the
// Mochi Application Interface Exception - see license.txt and license-exception.md.
import { useState } from 'react'
import { useMutation } from '@tanstack/react-query'
import { Trans, useLingui } from '@lingui/react/macro'
import { Button, ConfirmDialog, cn, getErrorMessage } from '@mochi/web'
import { GitMerge, CheckCircle2 } from 'lucide-react'
import projectsApi from '@/api/projects'
import { ConflictList } from './conflict-list'
import { requestStatusTextStyles } from './request-status-styles'

type MergeMethod = 'merge' | 'squash' | 'rebase'

interface MergeButtonProps {
  repositoryId: string
  source: string
  target: string
  canMerge: boolean
  objectTitle: string
  objectReadable: string
  projectId?: string
  /** The merge request the merge completes, which the server records merged. */
  requestId?: string
  /** Called with whether the server recorded the request merged itself. */
  onMergeComplete?: (recorded: boolean) => void
  disabled?: boolean
}

export function MergeButton({
  repositoryId,
  source,
  target,
  canMerge,
  objectTitle,
  objectReadable,
  projectId,
  requestId,
  onMergeComplete,
  disabled,
}: MergeButtonProps) {
  const { t } = useLingui()
  const [showConfirm, setShowConfirm] = useState(false)
  const [method, setMethod] = useState<MergeMethod>('merge')

  const mergeMutation = useMutation({
    mutationFn: async () => {
      const message = t`Merge ${objectReadable}: ${objectTitle}`
      const response = await projectsApi.merge(
        repositoryId,
        source,
        target,
        message,
        projectId,
        method,
        requestId
      )
      return response.data
    },
    onSuccess: (data) => {
      setShowConfirm(false)
      // An answer whose success is false merged nothing: the branches
      // conflicted since they were checked.
      if (data?.success === true) {
        onMergeComplete?.(data.recorded === true)
      }
    },
  })

  const handleMerge = () => {
    mergeMutation.mutate()
  }

  const merged = mergeMutation.isSuccess && mergeMutation.data?.success === true
  const refused = mergeMutation.isSuccess && !merged

  if (merged) {
    return (
      <div
        className={cn(
          'flex items-center gap-2 text-sm font-medium',
          requestStatusTextStyles.added
        )}
      >
        <CheckCircle2 className='size-4' />
        <Trans>Merged successfully</Trans>
      </div>
    )
  }

  const methodLabels: Record<MergeMethod, string> = {
    merge: t`Merge commit`,
    squash: t`Squash and merge`,
    rebase: t`Rebase and merge`,
  }

  return (
    <>
      <Button
        onClick={() => setShowConfirm(true)}
        loading={mergeMutation.isPending}
        disabled={!canMerge || disabled}
        icon={<GitMerge className='me-2 size-4' />}
        className='flex-1'
      >
        {methodLabels[method]}
      </Button>

      {mergeMutation.isError && (
        <p className='text-destructive mt-2 text-xs'>
          {getErrorMessage(mergeMutation.error, t`Failed to merge`)}
        </p>
      )}

      {refused && (
        <div className='mt-2 space-y-2'>
          <p className='text-destructive text-xs'>
            <Trans>The branches could not be merged.</Trans>
          </p>
          <ConflictList conflicts={mergeMutation.data?.conflicts ?? []} />
        </div>
      )}

      <ConfirmDialog
        open={showConfirm}
        onOpenChange={setShowConfirm}
        title={t`Merge`}
        desc={t`This will merge "${source}" into "${target}". This action cannot be undone.`}
        confirmText={methodLabels[method]}
        icon={<GitMerge className='size-4' />}
        isLoading={mergeMutation.isPending}
        handleConfirm={handleMerge}
      >
        <div className='space-y-2 px-1'>
          {(['merge', 'squash', 'rebase'] as const).map((m) => (
            <label
              key={m}
              className='flex cursor-pointer items-center gap-2 text-sm'
            >
              <input
                type='radio'
                name='merge-method'
                checked={method === m}
                onChange={() => setMethod(m)}
                className='accent-primary'
              />
              {methodLabels[m]}
            </label>
          ))}
        </div>
      </ConfirmDialog>
    </>
  )
}
