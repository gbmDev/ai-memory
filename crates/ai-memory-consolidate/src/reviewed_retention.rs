//! Explicitly reviewed page retention. Existing sweeps are independent.

use std::sync::OnceLock;

use ai_memory_core::{PageId, PagePath, ProjectId, WorkspaceId};
use ai_memory_store::{DecayParams, ReaderPool};
use ai_memory_wiki::Wiki;
use jiff::Timestamp;
use serde::Serialize;
use sha2::{Digest, Sha256};

use crate::sweep::{SweepError, access_breadth_for_scoring, cold_entry_for};

/// Versioned HTTP capability and digest domain.
pub const CONTRACT: &str = "ai-memory-reviewed-page-retention-v1";

static INSTANCE: OnceLock<WorkspaceId> = OnceLock::new();
const US_PER_DAY: i64 = 86_400_000_000;

/// Counts for a reviewed plan or the conditional result of applying it.
#[derive(Debug, Serialize)]
pub struct ReviewedRetentionReport {
    /// True for previews that perform no writes.
    pub dry_run: bool,
    /// Latest pages examined in this scope.
    pub candidates_evaluated: usize,
    /// Expired pages requiring separate historical cleanup.
    pub expired_pages: usize,
    /// Pages selected for conditional eviction.
    pub cold_pages: usize,
    /// Old tombstones requiring separate cleanup.
    pub tombstones: usize,
    /// Pages successfully evicted.
    pub applied: usize,
    /// Targets that no longer matched at execution time.
    pub skipped: usize,
    /// Conditional operations that returned an error.
    pub failed: usize,
}

/// Private selection behind an opaque digest. The caller never supplies targets.
pub struct ReviewedRetentionPlan {
    workspace: WorkspaceId,
    project: ProjectId,
    targets: Vec<(PagePath, PageId)>,
    /// Confirmation bound to this instance, scope and sorted page versions.
    pub digest: String,
    /// Counts at planning time.
    pub report: ReviewedRetentionReport,
}

fn digest(
    instance: WorkspaceId,
    workspace: WorkspaceId,
    project: ProjectId,
    targets: &[(PagePath, PageId)],
) -> String {
    let mut hash = Sha256::new();
    hash.update(CONTRACT.as_bytes());
    hash.update(instance.as_bytes());
    hash.update(workspace.as_bytes());
    hash.update(project.as_bytes());
    for (path, id) in targets {
        hash.update((path.as_str().len() as u64).to_be_bytes());
        hash.update(path.as_str().as_bytes());
        hash.update(id.as_bytes());
    }
    ai_memory_core::lower_hex(hash.finalize())
}

/// Collect eligible versions without mutating the store. Ancillary counts are
/// only used to refuse apply until they too can be bound to exact targets.
pub async fn plan(
    reader: &ReaderPool,
    workspace: WorkspaceId,
    project: ProjectId,
    params: &DecayParams,
    breadth_weight: f64,
) -> Result<ReviewedRetentionPlan, SweepError> {
    if !breadth_weight.is_finite() || breadth_weight < 0.0 {
        return Err(SweepError::InvalidBreadthWeight);
    }
    let candidates = reader.decay_candidates(workspace, project).await?;
    let breadth = access_breadth_for_scoring(reader, workspace, project, breadth_weight).await?;
    let now = Timestamp::now().as_microsecond();
    let mut targets = Vec::new();
    let mut expired_pages = 0;
    for candidate in &candidates {
        if candidate
            .expires_at_us
            .is_some_and(|expiration| expiration <= now)
        {
            expired_pages += 1;
        } else if let Some(entry) = cold_entry_for(candidate, &breadth, breadth_weight, params, now)
        {
            targets.push((entry.path, entry.id));
        }
    }
    targets.sort_unstable_by(|a, b| a.0.as_str().cmp(b.0.as_str()));
    let cutoff = now.saturating_sub(
        params
            .hard_delete_after_days
            .max(0)
            .saturating_mul(US_PER_DAY),
    );
    let tombstones = reader
        .decay_tombstones_before(workspace, project, cutoff)
        .await?
        .len();
    Ok(ReviewedRetentionPlan {
        workspace,
        project,
        digest: digest(
            *INSTANCE.get_or_init(WorkspaceId::new),
            workspace,
            project,
            &targets,
        ),
        report: ReviewedRetentionReport {
            dry_run: true,
            candidates_evaluated: candidates.len(),
            expired_pages,
            cold_pages: targets.len(),
            tombstones,
            applied: 0,
            skipped: 0,
            failed: 0,
        },
        targets,
    })
}

impl ReviewedRetentionPlan {
    /// Apply the exact materialized selection, preserving concurrent versions.
    /// The route must also check its configuration supports reviewed eviction.
    pub async fn apply(
        mut self,
        wiki: &Wiki,
        expected_digest: &str,
    ) -> Option<ReviewedRetentionReport> {
        if self.digest != expected_digest
            || self.report.expired_pages != 0
            || self.report.tombstones != 0
        {
            return None;
        }
        self.report.dry_run = false;
        for (path, id) in self.targets {
            match wiki
                .evict_page_if_latest(self.workspace, self.project, &path, id, None)
                .await
            {
                Ok(true) => self.report.applied += 1,
                Ok(false) => self.report.skipped += 1,
                Err(error) => {
                    tracing::warn!(%error, "reviewed retention: conditional eviction failed");
                    self.report.failed += 1;
                }
            }
        }
        Some(self.report)
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn digest_binds_page_path_version_scope_and_provider_instance() {
        let instance = WorkspaceId::new();
        let workspace = WorkspaceId::new();
        let project = ProjectId::new();
        let path = PagePath::new("notes/example.md".to_string()).unwrap();
        let id = PageId::new();
        let target = [(path.clone(), id)];
        let original = digest(instance, workspace, project, &target);
        assert_eq!(original, digest(instance, workspace, project, &target));
        assert_ne!(
            original,
            digest(instance, workspace, project, &[(path, PageId::new())])
        );
        assert_ne!(
            original,
            digest(
                instance,
                workspace,
                project,
                &[(PagePath::new("notes/other.md".to_string()).unwrap(), id)]
            )
        );
        assert_ne!(
            original,
            digest(instance, workspace, ProjectId::new(), &target)
        );
        assert_ne!(
            original,
            digest(WorkspaceId::new(), workspace, project, &target)
        );
    }
}
