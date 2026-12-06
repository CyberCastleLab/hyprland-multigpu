-- Hyprland de TESTE (multi-GPU). Config mínima e separada: não lê a config do dia a dia
-- e não abre Waybar nem scripts. Sai com SUPER + M.
local TV_TCL     = "desc:Technical Concepts Ltd Beyond TV 0x00010000"
local TV_SAMSUNG = "desc:Samsung Electric Company SAMSUNG 0x01000E00"

hl.monitor({ output = TV_TCL, mode = "3840x2160@119.88", position = "0x0", scale = 1 })
hl.monitor({ output = TV_SAMSUNG, disabled = true }) -- só a TCL (na 4090) no teste

hl.config({
    render = { direct_scanout = 1 },
    cursor = { no_hardware_cursors = 0 }, -- 0 = força cursor de hardware (necessário para direct scanout e mouse fluido na 4090)
    debug = { disable_logs = false, enable_stdout_logs = true },
    input = { kb_layout = "br,us" },
})

-- jogos de teste abrem em tela cheia sozinhos (requisito do envio direto)
hl.window_rule({ name = "vkcube-tela-cheia", match = { title = "vkcube" }, fullscreen = true })
-- uma janela pequena animada: muda só um pedaço da tela, como digitar ou um relógio
hl.window_rule({ name = "gears-pequena", match = { class = "es2gears" }, float = true, size = "400 400", center = true })

local mainMod = "SUPER"
hl.bind(mainMod .. " + M", hl.dsp.exit())
hl.bind(mainMod .. " + Return", hl.dsp.exec_cmd("kitty"))
hl.bind(mainMod .. " + F", hl.dsp.window.fullscreen({ action = "toggle" }))
hl.bind(mainMod .. " + C", hl.dsp.window.close())

-- O teste roda sozinho: espera a TV acordar, mede o vkcube na 4090 e fecha esta sessão.
-- Não precisa tocar no teclado.
hl.on("hyprland.start", function()
    hl.exec_cmd(os.getenv("HOME") .. "/www3/hyprland-multigpu/teste/medir.sh --sair")
end)
