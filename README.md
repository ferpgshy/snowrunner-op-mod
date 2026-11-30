# SnowRunner OP Mod

Mod OP para SnowRunner que modifica **todos os veículos** do jogo base + 48 mods do mod.io.

Desde a v6.3 o `initial.pak` OP é **gerado a partir do pak do seu próprio jogo**. Por isso o mod funciona em qualquer versão do SnowRunner e se refaz sozinho quando a Steam atualiza o jogo. Antes, o pak pronto ficava preso à versão em que foi gerado, e uma atualização do jogo deixava o mod quebrado (tela preta antes do menu).

## Como instalar

1. Baixe o **CONTEUDOS.zip** do último [Release](https://github.com/ferpgshy/snowrunner-op-mod/releases/latest)
2. Extraia a pasta `CONTEUDOS`
3. Execute **INSTALAR.bat** e responda **S**. Não precisa ser administrador

Pronto. O instalador também ativa a atualização automática: ele coloca na opção de inicialização do SnowRunner na Steam um atalho para o atualizador, algo como `"C:\Users\<você>\AppData\Local\SnowRunnerOPMod\iniciar.cmd" %command%`. Se a Steam estiver aberta, ela fecha e abre de novo sozinha por alguns segundos para isso. Nada mais da Steam é alterado, e um backup do arquivo de configuração fica ao lado dele (`localconfig.vdf.opmod-bak`).

## Quando o jogo atualizar

Nada a fazer. Ao abrir o jogo pela Steam, o atualizador vê que o `initial.pak` mudou, gera o OP para a versão nova e só então abre o SnowRunner. Quando não há nada a fazer, isso leva cerca de 1 segundo. Uma janela do cmd aparece por um instante e fecha sozinha quando o jogo abre.

Se a atualização automática não puder ser ativada (por exemplo, Steam instalada num lugar que o instalador não achou), o instalador mostra o texto para colar em **Biblioteca > SnowRunner (botão direito) > Propriedades > Geral > Opções de inicialização**, e o **ATUALIZAR.bat** faz o mesmo serviço à mão.

## O que o mod faz

| Recurso | Detalhes |
|---------|----------|
| Motores | 7 motores OP (700hp a 3000hp) |
| Câmbios | 4 câmbios de 8 marchas (45, 49, 52, 56 km/h) |
| Suspensões | 13 níveis (STOCK+ até DEUS) |
| Pneus | Pneu DEUS (grip 15.0 em todos os terrenos) |
| Guincho | 100m de alcance, 20x força |
| Diferencial | Bloqueio sempre ativo |
| Snorkel | Submersível (Y=10.0) |
| AWD | Sem custo de combustível |

## Requisitos

- Windows 10 ou 11 (usa o PowerShell 5.1, que já vem no Windows)
- SnowRunner via Steam
- [WinRAR](https://www.win-rar.com/download.html) **só para os mods do mod.io**. O `initial.pak` não precisa dele
- Mods do mod.io já baixados (se quiser os mods modificados também)

## Estrutura

```
CONTEUDOS/
├── INSTALAR.bat         # Instala tudo e configura a atualização automática
├── ATUALIZAR.bat        # Refaz o initial.pak depois de uma atualização do jogo
├── RESTAURAR.bat        # Volta o initial.pak original e desliga a atualização automática
├── op_mod.ps1           # Gerador/atualizador: lógica OP + leitura e escrita do pak
├── initial.pak          # Pak OP pronto, gerado para o build em initial.pak.json
├── initial.pak.json     # Build do jogo, hashes e contagens do initial.pak pronto
├── LEIA-ME.txt          # Instruções
└── modio_patch/         # XMLs modificados para 48 mods do modio
    ├── 1096632/         # Cada pasta = um mod
    └── ...
```

## O que o instalador faz

1. Acha o jogo pelo registro da Steam e pelo `libraryfolders.vdf`, em qualquer biblioteca e disco, e lê a versão (buildid) no `appmanifest`
2. Guarda um backup do `initial.pak` original em `%LOCALAPPDATA%\SnowRunnerOPMod\backup` (os 3 mais recentes)
3. Gera o `initial.pak` OP a partir desse original e confere antes de trocar: a mesma lista de arquivos do original, o CRC de todos e o marcador do mod. Só então substitui o arquivo, de forma atômica
4. Injeta os XMLs do `modio_patch` nos `.pak` dos mods do mod.io (WinRAR), sem apagar nada. A pasta de Documentos é a real do Windows, inclusive quando está no OneDrive
5. Ativa a atualização automática na opção de inicialização do SnowRunner, em todas as contas da Steam do PC

Se o `initial.pak` do jogo já tiver um OP antigo e não houver backup do original, o instalador usa o `initial.pak` pronto da pasta (quando é do mesmo build) ou pede para **verificar a integridade dos arquivos** na Steam e rodar de novo.

## Se algo der errado

- **A Steam diz "Missing executable" ou o jogo não abre:** a pasta `%LOCALAPPDATA%\SnowRunnerOPMod` foi apagada. Rode o **INSTALAR.bat** de novo, ou apague a opção de inicialização do SnowRunner na Steam. Para desinstalar, use o **RESTAURAR.bat** e não apague essa pasta à mão.
- **Não marque o `SnowRunner.exe` para rodar como administrador.** O jogo se reabriria pela Steam e o atualizador ficaria de fora.
- **Outras opções de inicialização** vão depois do `%command%`, e sem os caracteres `& | < > ^`.
- **O jogo abriu sem o OP:** o motivo fica em `%LOCALAPPDATA%\SnowRunnerOPMod\ultimo_erro.txt`, e o histórico em `atualizador.log`, na mesma pasta. Rodar o **ATUALIZAR.bat** mostra o que aconteceu.

## Desinstalar

- **RESTAURAR.bat** devolve o `initial.pak` original (do backup), desliga a atualização automática e tira o atalho da opção de inicialização na Steam. Outro caminho é *Verificar integridade dos arquivos* na Steam.
- **Mods do mod.io:** o instalador altera os `.pak` dos mods no lugar e **não** faz backup deles. Para voltar ao original, desinscreva e reinscreva o mod no mod.io.

## Para o mantenedor

O `initial.pak` do repositório serve de reserva (instalação manual, ou PC com um OP antigo e sem backup). Para regerar depois de uma atualização do jogo:

```
powershell -ExecutionPolicy Bypass -File CONTEUDOS\op_mod.ps1 -Modo Gerar
```

Isso grava `CONTEUDOS\initial.pak` e `initial.pak.json` a partir do pak original do jogo (ou do backup). Outros modos: `-Modo Status` mostra o estado atual. O log fica em `%LOCALAPPDATA%\SnowRunnerOPMod\atualizador.log`.

A lógica OP do `op_mod.ps1` é a do `build_winrar_v6.py` (no histórico do git, commit `9c018f5`), portada para C#. Ela foi conferida arquivo a arquivo contra a versão Python no pak do jogo, no pak da v6.2 e nos XMLs de 35 mods.
