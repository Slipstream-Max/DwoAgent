/// Items reserved for summary-request framing (system message, handoff label,
/// and any provider-added wrapper items).
pub const DEFAULT_ITEM_MARGIN: u64 = 10;

/// Even when a request is only slightly over the gateway item limit we keep a
/// meaningful recent tail instead of collapsing to a single message.
pub const DEFAULT_MIN_TAIL_ITEMS: u64 = 10;

/// Item-count budget for one compaction pass.
///
/// The token budget lives on [`super::CompactionPlanner`]; this type only
/// carries the second dimension used by gateways that cap the number of
/// `input` items per request.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct ItemBudget {
    /// Gateway-reported maximum number of input items.
    pub max_input_items: u64,
    /// Current encoded item count of the live context (including system).
    pub current_items: u64,
    /// Items reserved for summary-request framing.
    pub margin_items: u64,
    /// Lower bound for the preserved recent tail.
    pub min_tail_items: u64,
    /// Encoding key used to read per-message item counts, for example
    /// `responses-input-image-v1`.
    pub item_format: String,
}

impl ItemBudget {
    pub fn new(max_input_items: u64, current_items: u64, item_format: impl Into<String>) -> Self {
        Self {
            max_input_items,
            current_items,
            margin_items: DEFAULT_ITEM_MARGIN,
            min_tail_items: DEFAULT_MIN_TAIL_ITEMS,
            item_format: item_format.into(),
        }
    }

    /// Tail items required so the summary request fits under the item limit:
    /// `max(min_tail_items, current_items - max_input_items + margin_items)`.
    pub fn tail_items(&self) -> u64 {
        self.current_items
            .saturating_sub(self.max_input_items)
            .saturating_add(self.margin_items)
            .max(self.min_tail_items)
    }

    /// Maximum item count allowed for a request that must leave the configured
    /// margin.
    pub fn item_limit(&self) -> u64 {
        self.max_input_items.saturating_sub(self.margin_items)
    }
}

/// Diagnostics for a compaction plan. `full_mode_feasible` is the gate between
/// a single full-history summary and the chunked fallback.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Default)]
pub struct CompactionStats {
    pub summary_request_items: u64,
    pub final_items: u64,
    pub reserved_items: u64,
    pub reserved_bytes: u64,
    pub tail_items: u64,
    pub tail_met: bool,
    pub summary_met: bool,
    pub final_met: bool,
}

impl CompactionStats {
    pub fn full_mode_feasible(&self) -> bool {
        self.tail_met && self.summary_met && self.final_met
    }
}
