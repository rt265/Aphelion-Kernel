# SPDX-License-Identifier: GPL-2.0-only
# Verify the explicit requests in Kconfig fragments after olddefconfig.
# Usage: awk -f verify_config_fragments.awk .config fragment [...]
/^CONFIG_[A-Za-z0-9_]+=/ || /^# CONFIG_[A-Za-z0-9_]+ is not set$/ {
	if ($1 == "#") {
		symbol = $2
		value = "n"
	} else {
		eq = index($0, "=")
		symbol = substr($0, 1, eq - 1)
		value = substr($0, eq + 1)
	}
	if (NR == FNR)
		actual[symbol] = value
	else
		requested[symbol] = value
}

END {
	for (symbol in requested) {
		value = (symbol in actual) ? actual[symbol] : "n"
		if (value != requested[symbol]) {
			printf "ERROR: %s requested %s, got %s\n", \
				symbol, requested[symbol], value > "/dev/stderr"
			failed = 1
		}
	}
	exit failed
}
