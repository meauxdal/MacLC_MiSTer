# Load MacLC.qsf with the scaler startup guard: its two lines that bring in
# the stock framework files go to configs/framework.tcl, once.
set base_input [open MacLC.qsf r]
set base_settings [string map [list "\r" ""] [read $base_input]]
close $base_input
set base_source "\nsource sys/sys.tcl\n"
set base_qip "\nset_global_assignment -name QIP_FILE sys/sys.qip\n"
foreach base_line [list $base_source $base_qip] {
    if {[string first $base_line $base_settings] < 0} {
        error "Video startup guard: not found in MacLC.qsf: [string trim $base_line]"
    }
}
eval [string map [list $base_source "\nsource configs/framework.tcl\n" \
    $base_qip "\n"] $base_settings]
