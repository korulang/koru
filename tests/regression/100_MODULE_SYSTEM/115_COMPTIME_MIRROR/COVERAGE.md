# The comptime module-mirror wall — coverage manifest

Every comptime transform declared in `koru_std` MUST appear in the table below,
and prose-check **check D** fails the suite until it does. That is the whole
point: a transform added without a module mirror is invisible otherwise, because
the entry file collapses the file-derived name, the import-derived logical name
and the emitted `main_module` into one word — so nothing diverges until the
transform's subject lives somewhere else. Five libraries shipped the same class
of fault behind that collapse.

Column two is either the test directory that mirrors the transform, or a reason
it has none. The reasons are deliberately narrow; widen them only with a ruling,
because "no mirror" is exactly the state this file exists to make expensive.

| reason | meaning |
| --- | --- |
| `no-green-usage` | nothing green in the corpus to relocate. Also a finding about the suite, not a licence to skip. |
| `pins-unimplemented-surface` | its only usages are honest failing pins for a surface that does not exist yet. |
| `tested-in-koru-libs` | the transform lives in the sibling `koru-libs` repo and is exercised there. Listed for the record; check D does not enforce over out-of-repo libs. |

| transform | mirror-or-reason |
| --- | --- |
| `control:capture` | `115_024_capture_in_module` |
| `constructor:default` | no-green-usage |
| `constructor:struct` | `115_034_constructor_struct_in_module` |
| `field:mark-multiples` | `115_029_field_mark_multiples_in_module` |
| `field:new` | `115_004_field_new_in_module` |
| `field:new.on-stack` | no-green-usage |
| `fmt:fmt.blk` | no-green-usage |
| `fmt:ln` | `115_026_fmt_ln_in_module` |
| `guides:add` | pins-unimplemented-surface |
| `io:buffered` | `115_089_io_buffered_in_module` |
| `io:eprint` | no-green-usage |
| `io:eprint.ln` | no-green-usage |
| `io:print` | `115_035_io_print_in_module` |
| `io:print.blk` | `115_015_print_blk_in_module` |
| `io:print.ln` | `115_001_io_print_ln_in_module` |
| `kernel:init` | `115_005_kernel_init_in_module` |
| `kernel:pairwise` | `115_027_kernel_pairwise_in_module` |
| `kernel:self` | `115_016_kernel_self_in_module` |
| `kernel:step` | `115_028_kernel_step_in_module` |
| `liquid_template:emit` | `115_014_liquid_emit_in_module` |
| `list:new` | `115_025_list_new_in_module` |
| `parser:free` | `115_090_parser_free_in_module` |
| `parser:grammar` | `115_012_parser_grammar_in_module` |
| `parser:parse` | `115_012_parser_grammar_in_module` |
| `regex:match` | `115_013_regex_match_in_module` |
| `regex:scan` | `115_003_regex_scan_in_module` |
| `runtime:register` | `115_036_runtime_register_in_module` |
| `store:clear` | `690_265_clear_empties_a_store_and_fires_cleared_once` |
| `store:default` | no-green-usage |
| `store:insert` | `115_018_store_insert_in_module` |
| `store:new` | `690_079_store_declared_in_imported_module` |
| `grid:for` | `115_045_grid_in_module` |
| `grid:new` | `115_045_grid_in_module` |
| `grid:pool` | `115_045_grid_in_module` |
| `grid:pool-alloc` | `115_045_grid_in_module` |
| `grid:pool-free` | `115_045_grid_in_module` |
| `grid:stored` | `115_045_grid_in_module` |
| `grid:sweep` | `115_045_grid_in_module` |
| `grid:walk` | `115_045_grid_in_module` |
| `store:preorder` | pins-unimplemented-surface |
| `store:query` | `115_019_store_query_in_module` |
| `store:rule` | `115_042_store_rule_in_module` |
| `store:stored` | `690_079_store_declared_in_imported_module` |
| `store:stripe` | `115_022_store_stripe_in_module` |
| `store:take` | `115_023_store_take_in_module` |
| `store:watch` | `115_021_store_watch_in_module` |
| `vendor:bindings` | `115_047_vendor_bindings_in_module` |
| `switch:char` | `115_002_switch_char_in_module` |
| `taps:tap` | `115_033_taps_tap_in_module` |
| `testing:assert` | no-green-usage |
| `testing:assert.ok` | no-green-usage |
| `testing:test` | no-green-usage |
| `testing:test.harness` | no-green-usage |
| `testing:test.property.equivalent` | no-green-usage |
| `testing:test.with-harness` | no-green-usage |
| `trellis:check` | `115_039_trellis_check_in_module` |
| `trellis:enforce` | `115_038_trellis_enforce_in_module` |
| `types:bool` | `115_037_types_bool_in_module` |
| `types:float` | `115_032_types_float_in_module` |
| `types:int` | `115_031_types_nominal_in_module` |
| `types:string` | `115_031_types_nominal_in_module` |
| `foreign:struct` | `667_001_foreign_struct_registers` |
| `list:free` | `660_004_list_new_free` |
| `list:get` | `660_010_list_get` |
| `list:len` | `660_003_list_len_in_expr` |
| `list:pop` | `660_008_list_pop` |
| `list:push` | `660_005_list_push_len` |
| `proto:bool` | `690_295_bool_column_round_trip` |
| `proto:default` | `660_030_proto_default_door_container_ops` |
| `proto:f32` | no-green-usage |
| `proto:f64` | `665_001_proto_float_terminal_identity` |
| `proto:i16` | no-green-usage |
| `proto:i32` | no-green-usage |
| `proto:i64` | `690_285_lone_store_packs_two_placements` |
| `proto:i8` | no-green-usage |
| `proto:string` | `665_009_proto_terminal_vocabulary` |
| `proto:u16` | no-green-usage |
| `proto:u32` | no-green-usage |
| `proto:u64` | no-green-usage |
| `proto:u8` | no-green-usage |
| `pump:create` | `115_049_pump_run_in_module` |
| `channel:new` | `115_050_channel_in_module` |
| `channel:send` | `115_050_channel_in_module` |
| `channel:recv` | `115_050_channel_in_module` |
| `channel:close` | `115_050_channel_in_module` |
| `channel:default` | `115_050_channel_in_module` |
| `channel:consume` | `115_050_channel_in_module` |
| `rings:new` | `115_051_rings_in_module` |
| `rings:enqueue` | `115_051_rings_in_module` |
| `rings:dequeue` | `115_051_rings_in_module` |
| `supervisor:supervised` | `115_052_supervised_in_module` |
| `testing:assert.contains` | `115_053_testing_assert_in_module` |
| `testing:assert.eq` | `115_053_testing_assert_in_module` |
| `pump:default` | tested-in-koru-libs |
| `pump:run` | `115_049_pump_run_in_module` |
| `store:view` | `690_287_store_view_projects_shared_leaf` |
| `types:proto` | `665_007_identity_crosses_doors` |
| `types:enum` | `665_020_enum_mints_tag_set_resolves_in_compound` |
| `json:parse` | `115_054_json_parse_in_module` |
| `json:emit` | `115_055_json_emit_in_module` |
| `sqlite3:query` | tested-in-koru-libs |
| `vaxis:component` | tested-in-koru-libs |
| `vaxis:default` | tested-in-koru-libs |
| `vaxis:shader` | tested-in-koru-libs |
| `vaxis:view` | tested-in-koru-libs |
| `cell:capture` | `115_057_cell_capture_in_module` |
| `cell:open` | `115_056_cell_open_in_module` |
| `ctx:default` | `115_061_ctx_default_in_module` |
| `node:new` | `115_058_node_new_in_module` |
| `node:spawn` | `115_059_node_spawn_in_module` |
| `node:default` | `115_060_node_default_in_module` |
| `panic:catch` | `115_062_panic_catch_in_module` |
| `control:switch` | `115_064_control_switch_in_module` |
| `bits:alloc` | `115_066_bits_pool_lifecycle_in_module` |
| `bits:flip` | `115_065_bits_static_verbs_in_module` |
| `bits:free` | `115_066_bits_pool_lifecycle_in_module` |
| `bits:new` | `115_065_bits_static_verbs_in_module` |
| `bits:pool` | `115_066_bits_pool_lifecycle_in_module` |
| `bits:set` | `115_065_bits_static_verbs_in_module` |
| `bits:test` | `115_065_bits_static_verbs_in_module` |
| `cli:default` | `115_067_cli_default_in_module` |
| `guides:keyword` | `115_073_guides_keyword_in_module` |
| `json:emit.into` | `115_074_json_emit_into_ln_in_module` |
| `json:emit.ln` | `115_074_json_emit_into_ln_in_module` |
| `pump:spawn` | `115_075_pump_spawn_in_module` |
| `money:add` | `115_076_money_add_in_module` |
| `ontology:describes` | `115_077_ontology_describes_in_module` |
| `regex:replace` | `115_078_regex_replace_in_module` |
| `silence:add` | `115_079_silence_add_in_module` |
| `skills:new` | `115_080_skills_new_in_module` |
| `weights:add` | `115_085_weights_add_in_module` |
| `tree:node` | `115_081_tree_node_in_module` |
| `tree:mint` | `115_082_tree_mint_in_module` |
| `tree:fold` | `115_083_tree_fold_in_module` |
| `tree:dispose` | `115_084_tree_dispose_in_module` |
