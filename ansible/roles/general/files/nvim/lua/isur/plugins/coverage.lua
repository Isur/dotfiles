local keymap = require("isur.core.keymap")

return {
	{
		"andythigpen/nvim-coverage",
		dependencies = { "nvim-lua/plenary.nvim" },
		cmd = { "CoverageLoadLcov", "CoverageToggle", "CoverageSummary" },
		opts = {},
		keys = {
			keymap.lazy("<leader>tc", function()
				local file = vim.fs.find("coverage/coverage.info", { upward = true, path = vim.fn.expand("%:p:h") })[1]
				if not file then
					return vim.notify("No coverage/coverage.info found", vim.log.levels.WARN)
				end
				require("coverage").load_lcov(file, true)
			end, { desc = "Test: [t]est [c]overage load" }),
			keymap.lazy("<leader>tC", "<cmd>CoverageToggle<cr>", { desc = "Test: [t]est [C]overage toggle" }),
			keymap.lazy("<leader>tR", "<cmd>CoverageSummary<cr>", { desc = "Test: [t]est coverage [R]eport" }),
		},
	},
}
