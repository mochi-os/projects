// Copyright © 2026 Mochisoft OÜ
// SPDX-License-Identifier: AGPL-3.0-only
// This file is part of Mochi, licensed under the GNU AGPL v3 with the
// Mochi Application Interface Exception - see license.txt and license-exception.md.
// The object model itself is shared with the crm app — see @mochi/web
// types/entity-object. Only the project container, the request/repository
// integration and the response envelopes are app-specific and defined here.
import type {
  EntityAccess,
  EntityClass,
  EntityField,
  EntityFieldOption,
  EntityObject,
  EntityObjectLink,
  EntityView,
} from '@mochi/web'

// Project types
type ProjectAccess = EntityAccess

export interface Project {
  id: string
  fingerprint: string
  name: string
  description: string
  prefix: string
  owner: { local: boolean; name: string }
  server: string
  created: number
  updated: number
  // 0 while a freshly-subscribed project's bulk content is still arriving over
  // P2P; 1 once it has landed. The board shows a loading state until then.
  populated: number
  access: ProjectAccess
}

// Projects add per-class request settings; the rest of the class is shared.
export interface ProjectClass extends EntityClass {
  requests: string
}

export type ProjectField = EntityField
export type FieldOption = EntityFieldOption
export type ProjectView = EntityView

export interface ProjectTemplate {
  id: string
  name: string
  description: string
  icon: string
  version: number
  classes?: { id: string; name: string }[]
}

export interface ProjectDetails {
  project: Project
  classes: ProjectClass[]
  fields: Record<string, ProjectField[]>
  options: Record<string, Record<string, FieldOption[]>>
  views: ProjectView[]
  hierarchy: Record<string, string[]>
}

// Object types. Projects issue human-readable identifiers (PROJ-14), so number
// is always present here even though the shared model leaves it optional.
export type ProjectObject = EntityObject & {
  project: string
  number: number
}

export type ObjectLink = EntityObjectLink

export interface RequestData {
  id: string
  object: string
  type: string
  repository: string
  source: string
  target: string
  status: string
  title: string
  description: string
  draft: number
  created: number
  updated: number
  /** The repository's name, as the server of whoever chose it knew it. */
  name?: string
}

interface Repository {
  id: string
  name: string
  path: string
  url: string
}

interface Branch {
  name: string
  sha: string
  // The repository's default branch, resolved against git rather than the
  // stored column. Absent from an older repositories release.
  default?: boolean
}

export interface RepositoryListResponse {
  data: {
    repositories: Repository[]
  }
}

export interface BranchListResponse {
  data: {
    branches: Branch[]
  }
}

// A check or diff the repositories service could not make answers an error
// status with the reason, never one of these.
export interface MergeCheckResponse {
  data: {
    mergeable: boolean
    conflicts: string[]
    ahead: number
    behind: number
  }
}

export interface DiffResponse {
  // The unified diff.
  data: string
}

export interface MergeResponse {
  data: {
    success: boolean
    commit: string
    message: string
    // The files that kept the branches from merging, where success is false.
    conflicts?: string[]
    // True when the merge named its request and recorded it merged.
    recorded?: boolean
  }
}
