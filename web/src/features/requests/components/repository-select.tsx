// Mochi Projects: Repository select component
// Copyright © 2026 Mochisoft OÜ
// SPDX-License-Identifier: AGPL-3.0-only
// This file is part of Mochi, licensed under the GNU AGPL v3 with the
// Mochi Application Interface Exception - see license.txt and license-exception.md.
import { useQuery } from '@tanstack/react-query'
import { t } from '@lingui/core/macro'
import { Trans } from '@lingui/react/macro'
import {
  Select,
  SelectContent,
  SelectItem,
  SelectTrigger,
  SelectValue,
  naturalCompare,
} from '@mochi/web'
import { GitBranch } from 'lucide-react'
import projectsApi from '@/api/projects'

interface RepositorySelectProps {
  value: string
  /** The chosen repository's name, which the request keeps, for a viewer who
   * does not hold the repository and so does not list it. */
  name?: string
  onChange: (value: string) => void
  disabled?: boolean
}

export function RepositorySelect({
  value,
  name,
  onChange,
  disabled,
}: RepositorySelectProps) {
  const { data, isLoading, isError } = useQuery({
    queryKey: ['repositories'],
    queryFn: async () => {
      const response = await projectsApi.listRepositories()
      return response.data.repositories
    },
  })

  const repositories = [...(data || [])].sort((a, b) =>
    naturalCompare(a.name, b.name)
  )
  // A repository the viewer does not hold is named by the request itself.
  const held = repositories.some((repository) => repository.id === value)

  return (
    <Select
      value={value}
      onValueChange={onChange}
      disabled={disabled || isLoading}
    >
      <SelectTrigger className='w-full'>
        <div className='flex items-center gap-2'>
          <GitBranch className='text-muted-foreground size-4' />
          <SelectValue placeholder={t`Select repository`} />
        </div>
      </SelectTrigger>
      <SelectContent>
        {value && !held && name && (
          <SelectItem value={value}>{name}</SelectItem>
        )}
        {repositories.map((repository) => (
          <SelectItem key={repository.id} value={repository.id}>
            {repository.name}
          </SelectItem>
        ))}
        {isError && (
          <div className='text-destructive px-2 py-1.5 text-sm'>
            <Trans>Could not load repositories</Trans>
          </div>
        )}
        {repositories.length === 0 && !isLoading && !isError && (
          <div className='text-muted-foreground px-2 py-1.5 text-sm'>
            <Trans>No repositories available</Trans>
          </div>
        )}
      </SelectContent>
    </Select>
  )
}
