mod apply_patch;
mod manager;

pub use apply_patch::{
    PatchApplication, PatchChange, PatchFailure, apply_patch, count_patch_lines, mutation_targets,
};
pub use manager::{FileEditManager, FileEditResult};
