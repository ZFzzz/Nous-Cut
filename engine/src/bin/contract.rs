// SPDX-License-Identifier: AGPL-3.0-or-later
fn main() {
    println!(
        "{}",
        serde_json::to_string_pretty(&nous_cut_engine::contract_schema()).unwrap()
    );
}
