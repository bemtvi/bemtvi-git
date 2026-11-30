-- setup(): option defaults, validation, idempotence.

local expect = btv.test.expect

local here = btv.utils.dirname(debug.getinfo(1, "S").source:sub(2))
local root = btv.utils.dirname(here)
local S = dofile(btv.utils.joinpath(here, "support.lua"))

btv.test.describe("setup", function()
  btv.test.it("defines the diff-base options with their defaults", function()
    require("bemtvi-git").setup({})
    expect(btv.o["git.base"]).to_be("HEAD")
    expect(btv.o["git.merge_base"]).to_be(false)
  end)

  btv.test.it("takes new defaults, and a value set through btv.o still wins", function()
    btv.o["git.merge_base"] = false
    require("bemtvi-git").setup({ base = "main", merge_base = true })
    expect(btv.o["git.base"]).to_be("main")
    expect(btv.o["git.merge_base"]).to_be(false)
    require("bemtvi-git").setup({})
  end)

  btv.test.it("rejects an unknown or mistyped option", function()
    local ok, err = pcall(require("bemtvi-git").setup, { bse = "main" })
    expect(ok).to_be(false)
    expect(err:find("unknown option 'bse'", 1, true) ~= nil).to_be(true)
    ok, err = pcall(require("bemtvi-git").setup, { merge_base = "yes" })
    expect(ok).to_be(false)
    expect(err:find("merge_base must be a boolean", 1, true) ~= nil).to_be(true)
    -- An empty revision is not HEAD: it would name the index.
    ok, err = pcall(require("bemtvi-git").setup, { base = "" })
    expect(ok).to_be(false)
    expect(err:find("base must name a revision", 1, true) ~= nil).to_be(true)
  end)

  btv.test.it("maps ]c and [c, unless change_keys is false", function(t)
    local function mapped()
      local out = {}
      for _, m in ipairs(t:keymaps("n")) do
        if (m.lhs == "]c" or m.lhs == "[c") and m.buffer ~= true and (m.buffer or 0) == 0 then
          out[#out + 1] = m.lhs
        end
      end
      table.sort(out)
      return out
    end
    require("bemtvi-git").setup({})
    expect(mapped()).to_equal({ "[c", "]c" })
    require("bemtvi-git").setup({ change_keys = false })
    expect(mapped()).to_equal({})
    require("bemtvi-git").setup({})
    expect(mapped()).to_equal({ "[c", "]c" })
  end)

  btv.test.it(
    "maps the recommended <leader> keys with keymaps = true, and takes them back",
    function(t)
      local function ours()
        local out = {}
        for _, m in ipairs(t:keymaps("n")) do
          if (m.desc or ""):find("^git: ") then
            out[#out + 1] = m.lhs
          end
        end
        table.sort(out)
        return out
      end
      local leader = btv.g.mapleader
      btv.g.mapleader = " "
      local ok, err = pcall(function()
        require("bemtvi-git").setup({})
        expect(ours()).to_equal({})
        require("bemtvi-git").setup({ keymaps = true })
        expect(ours()).to_equal({ " ga", " gc", " gd", " gl", " gs", " gx" })
        -- They run their commands: <Space>ga opens the all-changes view.
        local dir = S.repo()
        S.write(dir, "f.txt", "x\n")
        t:cmd("cd " .. dir)
        t:feed("<Space>ga")
        t:wait_for(function()
          return require("bemtvi-git.diffall").state() ~= nil
        end, { tries = 300, interval = 10, message = "<Space>ga didn't open :GitDiffAll" })
        require("bemtvi-git.diffall").close()
        require("bemtvi-git").setup({})
        expect(ours()).to_equal({})
      end)
      btv.g.mapleader = leader
      require("bemtvi-git").setup({})
      assert(ok, err)
    end
  )

  btv.test.it("keeps the user's options when the plugin/ script runs after init.lua", function()
    -- An unmanaged plugin's `plugin/` scripts are sourced after `init.lua`, so the
    -- user's own setup() has already run by the time the auto-setup does.
    btv.o["git.base"] = nil
    require("bemtvi-git").setup({ base = "main", change_lines = false, untracked_changes = false })
    dofile(btv.utils.joinpath(root, "plugin", "bemtvi-git.lua"))
    expect(btv.o["git.base"]).to_be("main")
    expect(btv.o["git.change_lines"]).to_be(false)
    expect(btv.o["git.untracked_changes"]).to_be(false)
    require("bemtvi-git").setup({})
  end)
end)
