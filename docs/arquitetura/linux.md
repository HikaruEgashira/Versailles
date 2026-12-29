# Versailles no Linux

Só Ubuntu 26.04 com o GNOME dele (GNOME Shell 50, Wayland). O app é o mesmo núcleo do Mac e do Windows com outro adaptador.

## As três partes

| Parte | Onde | O que faz |
|---|---|---|
| App em Swift | `Sources/VersaillesLinux`, `Sources/VersaillesLinuxApp` | Tudo o que decide: sessão, trava de segurança, voz, Ajustes |
| Extensão do GNOME | `Resources/linux/versailles@versailles.dev` | O que o Wayland só deixa ao shell: janelas, mouse, teclas, foto da tela, atalho, pílula, barra e perguntas |
| Janela de Ajustes | `Resources/linux/settings.js` | Desenha as páginas que o app descreve. É outro processo, só enquanto está aberta. Traz a letra dela, a Adwaita Sans: a do Ubuntu é outra. A pílula usa o mesmo arquivo, numa lista de fontes só dela (`letters.js`): o resto do GNOME não a vê |

A leitura da tela é por AT-SPI, o barramento dos leitores de tela, falado direto pelo D-Bus (`AccessibilityBus`).

## O que veio do Windows e o que é dividido com o Mac

`Sources/VersaillesLinux/FromWindows` tem a sessão e a voz, tirados da versão Windows quando ela era menor. Os arquivos de mesmo nome em `Sources/VersaillesWindows` mudaram muito desde então e pedem o que o Linux ainda não tem, então por enquanto cada sistema tem os seus. Um arquivo sai dessa pasta quando o Linux passa a usar o do Windows ou o do Mac. Os Ajustes já são os do Windows: `LinuxSettings+System.swift` liga as páginas ao desktop, e `LinuxSettingsPage.swift` tem a de Permissões, que é só daqui, e as palavras que mudam (`onLinux`). O que o Linux ainda não faz fica em `WindowsSettings.missing`, e a página não o oferece. `LinuxSharedNames.swift` dá aos tipos daqui os nomes que eles usam. O alvo `CWinNative`, no Linux, é só a pasta `Sources/CWinNative/linux`: as funções em C que eles chamam, feitas com PulseAudio, SQLite e GLib.

`sharedWithMac`, no `Package.swift`, lista os arquivos do Mac que compilam aqui como estão, e `sharedTests` os testes deles que rodam aqui também.

Para usar mais um arquivo do Mac ou do Windows sem mudar o `Package.swift`, basta um link simbólico dele em `Sources/VersaillesLinux/Shared`. O teste dele entra igual, em `Tests/VersaillesLinuxTests/Shared`, quando importa também o `VersaillesLinux` (veja o começo de `CleanSpeechTests`). Continua a existir um arquivo só: quem muda a regra no Mac muda aqui também.

## Quem liga o quê na sessão

`WindowsSessionAssembly` só monta, começa e encerra a sessão. Cada parte liga o que é dela em um arquivo próprio, com o que guarda entre uma sessão e outra:

| Arquivo | O que liga |
|---|---|
| `LinuxVoiceSession` | Quem ouve e quem fala, a conversa aberta e o que a pessoa faz com a voz, a barra e o atalho (`heard`) |
| `LinuxWake` | A chamada pelo nome |
| `LinuxHoldToTalk`, `LinuxInvocation` | Segurar o atalho para falar e tocar para digitar, e para que serve a barra aberta. Os apertos ficam em fila: quem solta e aperta de novo logo em seguida é ouvido desde o segundo aperto. As regras são `ShortcutHold`, `WindowsHoldToTalk`, `WindowsInvocation` e `HeldAnswer`, os mesmos arquivos do Mac e do Windows |
| `LinuxLiveSpeech` | As palavras enquanto a pessoa fala. Ainda vazio |
| `LinuxSpeech` | Por que a voz falhou, nas palavras da pessoa: as do Windows, mais “sem servidor de som” |
| `LinuxMicrophone` | O microfone daqui por trás dos nomes dos arquivos do Windows (`WindowsAudio`, `MicrophoneCircumstances`, `MicrophoneInUse`) |
| `LinuxAgentTest` | O teste do microfone, com as palavras que o modelo deste computador ouve, e o que o teste falado do Assistente inicial pede daqui. O resto desse teste é o arquivo do Windows (`WindowsSessionAssembly+SpokenTest`) |
| `LinuxPresence` | O que o `logind` diz de quem está no computador: tela bloqueada, sono, outra conta na tela. Há alguém quando nem ele nem a extensão dizem o contrário |
| `LinuxScreenSession` | A leitura da tela, os programas instalados e abertos e quem executa cada passo |
| `LinuxMenuCommand`, `LinuxItems`, `LinuxMedia` | Menus e tela cheia, item novo, e o que está tocando |
| `LinuxTabSearch` | A busca de abas. Ainda não encontra nenhuma e não está ligada |
| `LinuxProviderSession` | Os serviços escolhidos, ou nenhum, e o motivo quando ninguém decide |

A extensão conta o que a pessoa fez em um `WindowsUIAction`. A pergunta aberta responde primeiro (`WindowsOverlay.handleAction`), depois a voz (`heard`), e o app fica com Ajustes e “Sair”. Um caso novo não obriga a mudar os outros. `.shortcut(fase, at:)` leva as teclas do atalho como se movem, no relógio do `MicrophoneTail`.

**Só no computador.** Quem escolheu isso tem `fastPathOnlyUserChoice` no `onboarding.json`, ao lado do `providers.json`. A sessão então nasce sem serviço nenhum: ninguém decide, escreve, ouve nem fala fora daqui, nem adianta nada. Um `onboarding.json` que não dá para ler vale como “sim”. A escolha fica em Configurações › Provedores, e guardar uma chave que decide a desliga, como no Mac. `LocalOnlySessionTests` monta a sessão do app com todos os serviços configurados e conta o que tentou sair.

**Quem decide vem primeiro.** Um modelo de texto só é oferecido quando há um de decisão que funciona (`models(in:)`), como no Mac: sem ele, nenhum pedido sai, e a pessoa lê o que falta.

**O chaveiro fechado não é chave que falta.** A `libsecret` responde “nada” nos dois casos, então `versailles_secret_read` pergunta de novo se há uma guardada. A recusa vira um `SecretAccessProblem`, que a pessoa ouve (`DecisionProblem.unreadableKey`), e nada é salvo por cima do que não deu para ler. Fechar a pergunta do chaveiro também não dá erro: por isso `setSecret` lê a chave de volta antes de dizer que guardou.

## Segurança

- **Um canal só dos dois.** A extensão abre o app e lhe entrega um soquete particular (`channel.js`, `ShellChannel.swift`). Ele não tem nome nem passa pelo barramento: nenhum outro programa da pessoa consegue abri-lo, escutá-lo ou ficar no lugar de um dos lados. A extensão só atende quem ela mesma abriu, e o app só aceita um soquete cuja outra ponta é o processo do GNOME desta sessão.
- No barramento fica só um pedido sem resposta, `Open`: abre o app ou, se ele já está aberto, os Ajustes. É o que o ícone faz. O app aberto de outro jeito não vê a tela nem age: pede `Open` e sai. Sem extensão para atender, ele fica aberto só para dizer nos Ajustes o que falta.
- O app não deixa os outros programas da pessoa lerem a memória nem os arquivos abertos dele (`versailles_keep_to_itself`). A foto da tela e a conversa com a janela de Ajustes também passam por soquetes só deles.
- `VERSAILLES_RESOURCES` só vale numa compilação de depuração. O que o pacote instala não olha essa variável.
- **Relatar um problema.** O texto é o mesmo do Mac e do Windows, já sem o que é pessoal, e só sai quando a pessoa clica em “Enviar”. O endereço vem de `report_url.txt`, que `package-linux.sh --report-url` põe ao lado do programa: só o administrador escreve ali, e o app não olha variável de ambiente. Sem ele, o relato é copiado ou salvo.
- O comando `versailles-linux` não vai no pacote. Quem testa em outra máquina o acrescenta com `scripts/package-linux.sh --diagnostics`, e a versão termina em `~diagnostics`.
- Sem extensão para atender, o app guarda o nome `dev.versailles.Versailles` para não abrir duas vezes. Se outro programa o tem, o app não abre, e um aviso do sistema diz qual programa fechar, quando dá para saber.
- Um clique do próprio agente nunca responde a uma pergunta: a extensão ignora nos botões dela o que ela mesma injetou, e o mouse do agente passa por baixo da pílula.
- Nada é clicado, digitado ou fotografado enquanto o sistema pede uma senha. Isso vale também para o que passa por fora da extensão, pelo AT-SPI: `ShellState.whenFree` recusa antes. A recusa é `ScreenOutOfReach`, como no Windows, e `GnomeShell.outOfReach` a dá antes de cada leitura da tela e de cada passo: `systemWindow` com o sistema perguntando, `unknownScreen` quando a extensão não responde.
- O teclado e o mouse da pessoa só são escutados enquanto há um pedido em andamento (`LinuxInputDriver.setWorking`) e nos até 6 s em que uma janela recém-aberta é mantida no lugar (`PlacedWindows`), e só chegam ao app como "tecla", "clique", "Esc" ou, só durante o pedido, "mouse mexido", nunca qual tecla. O movimento passa antes pela regra do Windows (`mouse.js`): tremor, evento sem deslocamento e o que o próprio app moveu não contam.
- A foto é tirada fora da visão geral, onde as janelas aparecem pequenas e a tarja das senhas cairia no lugar errado.
- A foto fica entre duas leituras completas, e a segunda nunca reaproveita a primeira: um campo de senha que apareceu no meio só está nela. O registro de diagnóstico guarda quanto levou cada etapa (`picture ms=…`), só os tempos, e `versailles-linux screenshot <arquivo> --times 10` mede do jeito que um pedido tira.
- O GNOME desenha a tela em uns 30 ms, mas leva de 0,5 a 1,3 s para escrever o PNG dela inteira, e não há outro jeito de receber a imagem sem uma permissão nova. Por isso `LinuxScreenSource.scale` pede a ele só a tela que interessa, já pequena. Nesse tamanho a borda de um campo se espalha pelos pixels vizinhos: a tarja leva 2 pixels a mais de cada lado. **Nunca use `global.stage.read_pixels`:** ele derruba o GNOME.
- O Chrome só monta a árvore da página quando alguém pede os atributos de uma janela (`GetAttributes`). Sem isso, um campo de senha não seria conhecido nem coberto. `AccessibilityBus.wake` faz esse pedido em todo caminho que olha uma janela.
- O Chrome conta as posições a partir da sombra da janela; a maioria, da borda. `ShellWindow.place` descobre pelo tamanho que o programa informa. Sem isso, a tarja das senhas e os cliques saem deslocados quando a janela não está maximizada.
- **Não ver é diferente de não haver.** `AccessibilityBus.secrets(of:)` devolve `[]` quando leu a janela e não achou campo de senha, e `nil` quando não conseguiu saber: o programa não respondeu, a leitura parou no limite ou ele não conta nada à acessibilidade. Com `nil`, a janela sai coberta por inteiro. A primeira leitura termina antes da foto e a segunda começa depois dela (`Hidden.paint(before:after:)`), e um campo que mudou de lugar entre as duas cobre a janela. O que outra janela tapa não é coberto, a não ser que ela seja um terminal, que pode ser transparente. Preço conhecido: programas que não falam com a acessibilidade (xterm, kitty, alacritty, muitos jogos) aparecem cobertos.
- **Navegadores** dizem de uma vez os campos de senha, as páginas e os quadros (`GetMatches`). Uma página que aparece sem nada dentro ainda não foi contada, e é coberta no lugar dela. Com uma caixa que prende a janela aberta (`alert`, a de entrar num site), o Chrome para de contar a página: a janela sai coberta por inteiro até a caixa fechar. Com um aviso marcado como `MODAL` aberto, os navegadores podem deixar de contar o que está atrás dele, tudo ou só uma parte: da página que o contém, ou da janela quando o aviso é do próprio navegador, sai coberto o que ninguém contou e tem algo desenhado (`behindNotices`, `LinuxScreenSource.drawn(in:of:)`). O fundo liso e o que a página conta continuam à mostra. O que eles abrem por cima (lista, calendário, menu) é outra janela, muitas vezes muda: quem conta o que há nela é a página, e `AccessibilityBus.holder(of:among:)` só aceita isso quando a página diz ter algo aberto naquele mesmo lugar. O GTK conta o conteúdo dos menus junto com a janela, mas em lugares que não são os do menu: por isso um menu dele só aparece quando a janela foi lida e não tem senha.
- **O GTK 4** conta todos os seus objetos numa resposta só (`Cache.GetItems`, em `AccessibleListing`). A lista diz o que cada objeto é, e não quem está na janela: widget escondido aparece nela como visível, no lugar de outro que falta porque ninguém perguntou dele ainda. Por isso cada objeto ainda diz por si quem tem dentro, todos perguntados de uma vez, e **a lista é pedida de novo depois das respostas**: enquanto elas chegam, um campo pode mudar de caixa ou virar senha. O que aparece no meio também é perguntado, até não sobrar nada. A janela só é dada por limpa quando a última lista concorda com todas as respostas e não tem senha nem página em lugar nenhum do programa, nem escondida. Se algo que alguém disse sumiu ou não respondeu, ela sai coberta: podia ser a senha que está na foto. Em qualquer outro caso é lida objeto por objeto, sem a lista, e uma senha vista um instante antes tem de aparecer nessa leitura. A janela em que já se viu senha é sempre lida assim, para a posição do campo não esperar. A leitura do que a janela mostra ao modelo usa a mesma lista: nome, papel, descrição e estado vêm dela, e só a posição, o texto, o valor e as ações são perguntados a cada objeto. Sem uma lista que concorde com as respostas, a leitura é a de antes, objeto por objeto.
- **Janelas de permissão do Linux** (os portais, o pedido do snap, as de senha do gpg e do ssh) nunca são clicadas nem recebem texto: `KnownApplications.isSecurityDialogOfLinux`. A escolha de arquivo do GNOME é do Arquivos e continua funcionando.
- **Programa sem arquivo `.desktop`** chega com o caminho do executável. `KnownApplications` olha o último pedaço dele, e um programa que tem um terminal aberto (`/dev/ptmx`) conta como terminal, com qualquer nome.
- **Teclas pelo que fazem aqui.** `KeyCombo.meaning(at:)` lê cada tecla pelo que ela faz no GNOME e nos programas do Linux antes de julgar: `Ctrl+D` apaga a mensagem no Evolution, `Alt+←` sai da página com o que foi escrito nela, `Alt+S` responde a um diálogo. A regra é a do Windows, no mesmo arquivo (`WindowsKeys.swift`), porque o teclado é o mesmo. O que a pergunta escreve é o que o `LinuxInputDriver` digita: os dois leem `KeyCombo.typedOnLinux`. `CommonCommand.keys(on: .linux)` diz com que tecla se faz cada pedido, e fica vazio onde nenhuma faz.
- **Comandos de terminal.** `AbsoluteBlockDetector` conhece os do Linux que nunca são rodados pela pessoa: os que mostram senhas guardadas, os que desligam a proteção do computador e os que apagam um disco ou uma pasta de que o sistema precisa.
- **Arquivos que rodam ou instalam** quando são abertos por um endereço `file:` (`.deb`, `.rpm`, `.AppImage`, `.run`, `.desktop`, `.flatpakref`, `.snap`) pedem confirmação, como um instalador no Mac.
- **Janela de outro processo** nunca responde pelo programa: `AccessibilityBus.siblings(of:)` só aceita o mesmo processo, ou o mesmo Flatpak.
- **Números que vêm de outros programas** passam por `BusValue.whole` e `AccessibilityBus.place`, que recusam o que não cabe ou não é número, em vez de derrubar o app.
- O GTK 4 esquece o recheio das caixas em volta quando diz onde um elemento está. A tarja vai do lugar informado até o verdadeiro, calculado pela sobra de cada caixa (`AccessibilityBus.cover`); às vezes cobre mais que o campo. Limite conhecido: recheio bem maior de um lado que do outro. O contorno do que vai ser clicado usa o lugar informado: numa lista do gerenciador de arquivos fica até uns 30 pontos acima e à esquerda. O `GetAccessibleAtPoint` do GTK faz a mesma conta e não serve de prova.
- Na pílula, só aprova o clique ou o toque da mão da pessoa: aperto e soltura num aparelho de verdade, sobre o botão da mesma pergunta. Os botões só aparecem 850 ms depois da pergunta, como no Mac, e o app não aceita um “sim” dado antes disso. Um aperto feito antes, mesmo que o Shell só o ouça depois, não conta. Teclas, leitores de tela e mouses virtuais não aprovam; recusar vale de qualquer jeito. A pergunta sai do mesmo `ConfirmationGate` do Mac: uma por vez, sem senha nem chave no texto, e “Parar” a recusa na hora. Um “sim” escrito na barra por um teclado virtual, o da tela inclusive, também não aprova.
- Com a tela bloqueada a extensão recusa tudo, e o app fecha o microfone, para de falar, interrompe o pedido em andamento com a pergunta dele e esquece a conversa. Nenhum microfone abre enquanto isso, nem o que já estava abrindo: a própria voz recusa, e descarta o que ouviu antes do bloqueio (`HeardSinceTheLock`). O canal continua, e no desbloqueio o app se mostra de novo. Se a pessoa desliga a extensão, o canal fecha e o app sai. O que ainda esperava a vez quando isso acontece não é mais feito, e um botão do mouse que o app segurava é solto. Com um pedido por terminar, a pílula já não existe: o app diz num aviso do sistema o que não foi feito ("O texto não foi escrito" quando era para escrever), e o `versailles-linux run` sai com código 1 (`ExtensionTurnedOff`).
- **Tela que só apaga.** O GNOME sobe a mesma cortina e desliga a extensão, mas ninguém bloqueou: a extensão diz `dark`. O pedido em andamento e o que espera por ele continuam, e o app só para de esperar o nome e joga fora o som guardado. O bloqueio que vier depois é dito quando acontece.
- **O que o `logind` diz** (`LinuxPresence`). A sessão é a que o `logind` mostra para a pessoa (`User.Display`): o app nasce do `systemd` do usuário, que não está em sessão nenhuma. Dela se ouvem `Lock`, `Unlock`, `LockedHint` e `Active`, e do sistema `PrepareForSleep`; bloqueio, sono e troca de conta fazem o mesmo que o aviso da extensão. Ao acordar ou voltar, a pessoa só conta como presente quando o `logind`, um sinal ou a extensão disserem como a tela está; até lá ele é perguntado de novo, cada vez com menos pressa. Parado, nada roda.
- O motor das vozes fica na pasta da pessoa e roda dentro do app. `library.c` copia cada biblioteca para a memória, sela a cópia, confere o SHA-256 dela e só então a carrega. Custa cerca de 0,1 s, uma vez por execução do app.
- Os programas chamados (`curl`, `tar`, `unzip`, `espeak-ng`) são os de `/usr/bin`, sem olhar o `PATH`.

## Sem mouse e sem ver a tela

- **Teclado.** Ctrl+Alt+Tab leva à pílula e à resposta, como leva à barra do GNOME. Tab anda pelos botões, Enter aperta e Esc devolve o teclado à janela de antes. “Confirmar” não obedece ao Enter: diz ali mesmo que se confirma com clique, toque ou “sim” na barra.
- **Leitor de tela.** O app manda `Say` com o que acabou de desenhar, já sem senhas, e a extensão o anuncia pelo AT-SPI (`object:announcement`). Vai a pergunta, a dica, o estado e a resposta inteira, uma vez cada; nunca a resposta pela metade. Pergunta e erro interrompem o que o leitor estiver dizendo.

## O que cada programa conta de um jeito

- **Janela nos lados e nos cantos.** Sem tecla: a extensão põe a janela na parte pedida da área livre do monitor dela (`Place`), em qualquer programa, terminal também. A que precisa de mais espaço que o lugar fica como estava, e o Versailles diz que não deu.
- **Escala da tela.** O shell trabalha em pontos. O Chrome diz em pixels os lugares da página, e em pontos o resto da janela; os programas de X11 dizem tudo em pixels; o Firefox diz em pontos, mas quer em pixels o ponto que se pergunta a ele (`GetAccessibleAtPoint`). `WindowLayout` e `AccessibilityBus.scale(ofPage:in:)` cuidam disso. Errar aqui põe a tarja da senha no lugar errado.
- **Janela que acabou de abrir.** “Abre o Terminal na direita” põe a janela no lugar assim que o shell a mostra, sem esperar o programa responder ao AT-SPI, o que leva de meio segundo a um segundo (`WindowPlace.isMovedByTheSystem`). Quem espera por uma janela é acordado pelos avisos `window` e `focus` (`GnomeShell.firstState`). Um programa que muda sozinho o tamanho da janela depois disso é esperado até parar, e ela volta para o lugar (`PlacedWindows`), no máximo duas vezes nos 6 s. Só aquela janela, pelo número dela: se ela perde o foco, fecha ou dá lugar a um diálogo, nada mais é movido. A mão da pessoa sempre ganha: um clique ou uma tecla desde que a janela abriu, ou um “para”, encerra tudo, e quem confere isso por último é a extensão, no instante de mover (`PlaceAgain`).
- **Listas do GTK 3 e planilhas do LibreOffice** não entregam as linhas como filhos: são tabelas a que se pergunta por ponto ou por linha e coluna (`cellsShown`). Só entra na leitura o que aparece.
- **Busca de senhas.** `Collection.GetMatches` só é usado no Firefox e nos Chromium. No LibreOffice ele anda por todas as células possíveis e trava o programa; nos outros a árvore é percorrida.
- **Células** são clicadas com o mouse. Selecionada pelo AT-SPI, a célula fica só marcada, e o texto seguinte iria para a célula onde o cursor estava. O LibreOffice também cria outro objeto para a mesma célula a cada pergunta, por isso ela é reconhecida pelo lugar na tabela.
- **Documento do Writer** é um campo só, com o texto dos parágrafos que aparecem. No AT-SPI cada parágrafo tem o foco sozinho, e cada Enter cria outro.
- **Tocador de vídeo do Chrome** (`<video controls>`) responde “vídeo” no lugar de cada um dos seus controles, e a barra guarda um tempo velho enquanto o vídeo toca. A regra é a do Mac, no mesmo arquivo (`SettledHitTest`): nesse tocador a barra conta como descoberta, e um passo para a frente e outro para trás, com as ações do próprio Chrome, dizem onde o vídeo está antes de pular.
- **Menus fechados** têm a árvore inteira montada em programas grandes; a leitura para no estado do que não aparece.

## Voz

- **O modelo** (Parakeet, pelo sherpa-onnx) é um só para o app inteiro e sai da memória 60 s depois do último uso. Fica enquanto “Manter a voz sempre pronta” ou “Acionar pela voz” está ligado (cerca de 1 GB). A sessão que o usa é a do Mac, `ParakeetSpeechSession`.
- **O que é dito enquanto o modelo carrega** não se perde na chamada pelo nome: espera no `NameMicrophone`, com a idade de cada pedaço de som, porque o `WakeListener` desiste de uma frase em menos tempo do que uma carga leva. Guarda pelo menos os últimos 10 s, só na memória, e isso some se a tela bloquear, se a escuta parar ou se o microfone passar ao atalho. O pedido pelo atalho espera na fila do próprio modelo. Se a carga falha, o que esperava pelo nome é descartado e a pílula avisa uma vez; quem usou o atalho lê o motivo na resposta.
- **Só o pedido sai.** Quem usa um serviço de voz da internet manda para ele só a frase dita depois do atalho. O que o microfone ouve por conta própria (a conversa aberta, a resposta a uma pergunta, o que vem depois do nome) é lido aqui ou por ninguém: é o `OnlyTheRequestLeaves` do Windows. Sem um modelo neste computador para o idioma da pessoa, o microfone não abre sozinho.
- **Uma thread.** Com mais, o motor gira meio segundo depois de cada leitura: quatro gastavam 4,9 s de processador para ler 3 s de som, e uma gasta 0,18 s.
- **O idioma.** O modelo descobre o idioma pelo som, e uma frase curta não basta: “para” saía “But”, e o nome, “Версай”. `ParakeetOpening` põe antes do som algumas palavras do eSpeak no idioma da pessoa e tira do texto o que veio delas.
- **Voz das respostas.** Sem nada baixado, fala o eSpeak NG do Ubuntu. Com a “Voz natural” dos Ajustes, falam duas vozes do Piper (Cadu em português, Norman em inglês), uma frase por vez, em uns 0,25 s cada (`LinuxAnswerVoice`). O eSpeak só escreve como as palavras soam, como programa à parte, porque a licença dele é GPL. Quem faz o som é o ONNX Runtime que já vem com o motor da escuta, chamado direto (`piper.c`).
- **Por que não o Piper do sherpa-onnx.** Ele corta o primeiro som de cada frase (“Versalhes” saía “Era Salles”), porque esquece a pausa depois da marca de começo. E os dados de pronúncia do eSpeak do Ubuntu são mais velhos que os do treino: com eles o reconhecedor errava 28 palavras em 276, e com os do pacote `piper-tts` erra 6. Por isso o download traz esses dados.
- **Chamar pelo nome.** `LinuxWake` liga o `WakeController` do Mac ao microfone daqui. Parado, só mede o volume (1% de um núcleo); o modelo só lê quando alguém fala. Fecha com a tela bloqueada e nunca usa um reconhecedor de fora.
- **A frase em dúvida.** Depois de um pedido, uma frase sem o nome que a regra deste computador não toma como pedido fica aqui e é ignorada. No Mac e no Windows, se ela pode continuar a conversa, o modelo de texto diz se é para o app (`RecentConversation.mayGoOn`).
- **O nome pelo som.** `SoundOfTheName` faz em C as contas da rede do Mac (`docs/pesquisa/som-do-nome.md`), com os mesmos pesos e limites. Com cinco vozes naturais, 192 de 234 chamadas foram ouvidas; só pelo texto eram 118. Enquanto algo toca, uma chamada só pelo som precisa da prova de que foi uma pessoa.
- **O som do próprio computador.** Enquanto algo toca numa caixa de som, `audio.c` ouve também a saída padrão, e `PlayedSound` tira esse som do microfone. Um aviso do servidor de som diz quando começa e quando para; em silêncio, nada é aberto. O que a saída diz ser (fone, caixa) não basta para calar a comparação: num fone de verdade o microfone não ouve o que tocou, e a voz da sala é medida como tal. Numa saída que se diz fone, uma palavra curta que só se parece com o que tocou conta como da sala quando a saída é a mesma, dizendo o mesmo, há 3,5 s antes dela, ela não é uma cópia clara dele nem segue o ritmo dele, o que tocou está guardado há 4 s ou mais antes dela e nada dele aparece no microfone nos 9,6 s até o fim dela, com qualquer atraso que caiba neles, em cada canal e na soma dos dois. Se uma parte desses segundos já foi descartada, não há prova. Trocar de saída tira isso das palavras ditas antes. Na dúvida, o app pergunta de novo. Só conta como calada uma saída de aparelho (ALSA ou Bluetooth) muda ou no zero; uma saída virtual conta como som. Com algo tocando fora da saída padrão, ou até 3 s antes das palavras, o som não prova quem falou. As contas são as do Mac: `EchoCanceller`, `CleanSpeech`, `VoiceEvidence`, `PlayedSilence` e `NearbyVoice` compilam aqui sem mudança, sobre o `PortableAccelerate`, o mesmo do Windows.
- **Quem falou.** Primeiro pelo som, como no Mac. Sem certeza, o mesmo modelo lê o que tocou, e `PlayedWords` compara as palavras e o ritmo. Mais rígido que no Mac: o ritmo conta também quando não se leu nada do que tocou. O que veio da caixa de som é ignorado; o que ficou em dúvida segue a regra de quando há som tocando.
- **Vídeo ou chamada.** Um navegador que toca é um vídeo quando nenhum navegador, app de chamada ou programa sem nome usa o microfone e nenhuma janela de navegador tem o título de uma reunião (uma página do YouTube não conta). Só o título da aba da frente é visto. A regra é a dos outros sistemas (`MediaPlaybackProbing`).
- **Um microfone só.** `RoomMicrophone` abre o microfone uma vez para todos que escutam. Cada abertura alinha de um jeito o microfone com o que toca, e o filme vazava 1 a 2 s depois de cada chamada.
- **O som guardado some.** Enquanto só o nome é esperado, ficam os últimos 5 s do som ouvido junto com o que o computador toca (`VoiceEvidence.secondsOfOneBreath`), e nada 3 s depois de ele parar de tocar. Um pedido em andamento, e a janela aberta depois dele, guardam até 20 s. Uma fala cujo começo já sumiu não é julgada: fica a dúvida, e não o que o resto dela diria. O som que ficou para julgar a última fala some assim que ela é julgada, e no máximo 3 s depois de o microfone fechar. A resposta de quem falou fica, sem o texto, para quem perguntar de novo pelas mesmas palavras. Bloquear a tela, dormir, trocar de usuário, sair do app e desligar a escuta apagam tudo na hora (`RoomMicrophone.forgetSound`). Uma escuta nova nunca lê o som da anterior.
- **O relógio é o da captura.** Cada pedaço de som leva a hora em que saiu do microfone (`AudioChunk.hostTimeNanos`), calculada com o atraso que o servidor de som informa, e não a hora em que o app o leu. `AudioInput.latency` diz só o atraso do aparelho. O que o filtro de eco segura fica com a hora dele e sai quando o microfone fecha.
- **Trocar ou tirar o microfone** no meio de uma frase não a encerra: `audio.c` abre o novo e ouve o antigo até ele entregar tudo. Se o que estava em uso some, segue com o que houver. Desligado no sistema (mudo), o pedido diz isso logo; a escuta do nome espera ele voltar.
- **O que vem antes da voz** não é lido (`ParakeetOpening.beforeTheVoice`): numa conversa aberta eram até 13 s de resto de filme junto com o pedido.
- **Sem segunda leitura.** O `SecondReader` do Mac relê com o modelo escolhido o que o reconhecedor da Apple escreveu. Aqui é o próprio modelo que ouve desde o nome.
- **Durante um pedido** feito pela voz, `StopOnlyListener` escuta só o que o interrompe e a resposta de uma pergunta.

## Versão nova

A regra é a do Mac e do Windows (`UpdateModel`), com a mesma linha em Configurações › Geral. Uma vez por dia, no fim de um pedido ou quando a pessoa volta ao computador, o app pergunta ao GitHub qual é a última versão, sem mandar nada sobre ela (`UpdateTransfer`). O primeiro olhar também pode vir 3 minutos depois de o app abrir. Fora isso nada roda (`LinuxUpdates`).

O app baixa a versão nova sozinho e avisa, mas só instala quando a pessoa clica em Instalar: isso pede a senha de administrador, que é dela (“O pacote”, abaixo). O aviso aparece uma vez por versão, quando não há pedido em andamento com a pessoa por perto e sem digitar há 5 s. Se não couber, tenta de novo por 2 minutos e depois espera o próximo pedido ou desbloqueio. Uma cópia que não veio do pacote só avisa, e o botão abre a página do lançamento. Um lançamento sem o pacote do Linux não conta como versão nova. Sem internet, com resposta estranha ou com versão igual ou menor, não há aviso. Um pacote com `~` na versão, como o de diagnóstico, não procura.

Para provar antes de publicar, uma compilação de depuração aceita `--update-feed <arquivo>`, no formato de `docs/publicar-versao.md`.

## Protocolo da extensão

O app recebe o soquete no descritor 3 e a versão do contrato em `VERSAILLES_CHANNEL`. Nele os dois falam D-Bus sem barramento, no objeto `/dev/versailles/Shell`, com os métodos e o sinal abaixo.

O GNOME só lê uma extensão quando a pessoa entra na conta. Depois de trocar o pacote, a antiga continua ligada até ela sair e entrar de novo, e as duas partes podem não se entender. Por isso o pacote escreve a versão dele na extensão, que a passa em `VERSAILLES_EXTENSION`. Se for outra que não a instalada, o app pede num aviso do sistema para sair e entrar (`ShellChannel.waitsForLogin`): ao abrir, mesmo quando a versão do contrato não serve e ele tem de sair, e ao abrir os Ajustes, para quem trocou o pacote com o app aberto.

- `Call(método, argumentos em JSON)` devolve JSON. Os métodos estão em `METHODS`, no `extension.js`.
- `Arrow` move a seta que mostra onde o app age: `travel` (devolve em quantos milissegundos ela chega), `click`, `type` e `leave`. Os tempos e as curvas são os do Mac e ficam no começo do `cursor.js`. O app espera só a viagem e mais um quadro. O anel do clique termina sozinho, e nada o espera.
- `Picture(arquivo, cursor)` escreve um PNG no arquivo recebido.
- `PictureOf(arquivo, cursor, área, escala)` faz o mesmo só com aquela parte da tela, já desenhada naquela escala: `1` é um pixel por ponto. Responde assim que a tela foi pintada, e escreve o PNG depois: enquanto ele vem, o app já confere as janelas de novo. Uma extensão antiga não o conhece, e o app volta a usar `Picture` até a pessoa sair da sessão e entrar de novo.
- Enquanto uma foto é tirada, o app ouve o que os programas contam que entrou ou saiu das janelas deles (`AccessibilityBus.watch`). Se algo particular mudou no meio, a foto é jogada fora e tirada outra, uma vez só; se mudar de novo, as janelas daquele programa saem cobertas. Fora da foto ninguém ouve nada.
- `Call("Drawn")` diz o que as janelas desenharam nos últimos segundos, onde e quando, e em que instante a foto foi pintada. Os navegadores desenham a página antes de contar o que há nela: se a janela mudou pouco antes da foto, o app espera esse tempo antes de conferir de novo, e o que mudou antes e depois da foto sai coberto, menos o que a página conta como imagem ou vídeo (`ShellDrawn`). O Chrome conta logo o que falta quando lhe perguntam o que há num ponto da página: feita a pergunta e parados a página e o navegador, a espera acaba antes (`AccessibilityBus.hurry`, `PageRest`). Cada quadro de outro site é perguntado também, e a página que não para nunca (um relógio, um carrossel) conta por descansos somados. Numa página parada não há espera. Com a máquina cheia ninguém sabe quanto o Chrome demora: a pergunta é feita depois da espera inteira e, sem resposta, sai coberto o que mudou nos segundos antes da foto. A extensão só anota enquanto um pedido corre ou fotos são tiradas, e uns segundos depois. Sem anotação, tudo o que aparece do navegador sai coberto.
- Na extensão, uma região (`Mtk.Region`) só é perguntada se toca um retângulo: as funções dela que devolvem um retângulo não funcionam em JavaScript e derrubam o GNOME Shell com a sessão inteira.
- O sinal `Event(mensagem)` conta ao app o que aconteceu.

Cada mensagem é um objeto JSON:

```json
{"version":1,"id":42,"at":81234567,"until":82734567,"about":41,"kind":"gesture","details":{"phase":"pressed"}}
```

| Campo | O que é |
|---|---|
| `version` | A versão do contrato, hoje 1. Outra não é lida. Muda quando um campo ou um tipo muda de sentido; um tipo novo não muda a versão, e quem não o conhece o ignora |
| `id` | Conta de um em um. Uma mensagem com número já passado é ignorada |
| `at` | Quando aconteceu, em microssegundos do relógio monotônico, o mesmo do `DispatchTime` e do `MicrophoneTail`. Hoje é a hora em que o aviso foi montado (`channel.js`), e não a hora original do evento da tecla (`shortcut.js` guarda `event.get_time_us()`, mas ainda não o repassa ao transporte) |
| `until` | Validade: a partir daí não se age mais por ela. Só o que começa ou aprova algo vence. O que para, recusa ou desfaz vale sempre, com ou sem `until`. O que começa ou aprova sem `until` é recusado |
| `about` | A mensagem de que esta é continuação |

| `kind` | `details` | Vale por | Quem manda hoje |
|---|---|---|---|
| `gesture` | `phase`: `pressed`, `repeated`, `released` ou `cancelled` (outra tecla entrou). As três últimas trazem em `about` o `id` do aperto | `pressed` 1,5 s | atalho. Com algo escrito na barra, o aperto a fecha e nada é contado. Com a barra vazia, o app recebe o aperto e decide: tocar fecha, segurar fala |
| `presence` | `here`; se falso, `why`: `locked`, `dark` (a tela só apagou) ou `off` (extensão desligada) | sempre | extensão |
| `window` | `change`: `opened`, `changed` ou `closed`; `id`; `window`, igual a um item de `Windows`, menos em `closed`. `opened` vem no primeiro quadro desenhado, e `changed` no máximo a cada 50 ms | 1 s | extensão, depois de `Watch` |
| `focus` | `id` da janela que tem o teclado ou nulo; `takesText`: um campo dela aceita texto | 1 s | extensão, depois de `Watch` |
| `takenBack` | nada; `about` diz qual mensagem deixou de valer | sempre | ninguém ainda |
| `key`, `click`, `escape` | `x`, `y` | sempre | extensão, depois de `Watch` |
| `move` | `x`, `y`: a pessoa mexeu o mouse | sempre | extensão, depois de `Watch` com `moves` |
| `approved`, `denied` | `id` da pergunta | `approved`, o que resta do prazo dela | pílula |
| `shortcut`, `voice`, `text` (`text`, `apps`, `question`, `drawnFor`) | `apps`: os programas marcados com `@`, com `id` e `name`, na ordem em que estão no texto. Cada um ocupa um U+FFFC em `text`. Com uma pergunta na tela, `question` é o `id` dela e `drawnFor` há quantos milissegundos ela estava desenhada quando o Enter foi apertado. O app só aceita um “sim” digitado com o `id` da pergunta aberta e 850 ms ou mais; sem isso (inclusive de uma extensão antiga) restam o botão e a voz, e um “não” continua valendo | 2 s, 2 s e 30 s | menu e barra |
| `field` | `state` do campo da barra: `blank` (aberto e vazio), `touched` (mexido e vazio), `written` ou `gone` (fechado). O app fecha sozinho a barra que ninguém usa, como no Mac e no Windows | sempre | barra |
| `mention` | `turn`, `text` e `caret`: o que está escrito na barra, quando há um `@` antes do cursor, contado em UTF-16. O app responde com o método `Mentions`: o mesmo `turn`, onde está o `@` e até seis programas | sempre | barra |
| `stop`, `quit`, `settings`, `welcome`, `opened`, `quiet`, `cancelled` | nada | sempre | pílula, barra e menu |

`ShellMessage.swift` lê as mensagens e `ShellInbox` aplica as regras de validade e de ordem: uma soltura só chega se o aperto dela chegou. O que acontece antes de o app fazer o primeiro pedido espera por ele, e chega com a hora em que aconteceu. Quem depende das mensagens não precisa do GNOME para testar: `FakeShell`, em `Tests/VersaillesLinuxTests`, é a outra ponta de um canal de verdade, responde o que o teste disser e manda qualquer mensagem da tabela, inclusive as que a extensão ainda não manda.

## O pacote

Quem monta usa `scripts/package-linux.sh`; os passos de uma versão estão em `docs/publicar-versao.md`. Sai um `.deb` só, que põe tudo em `/usr`: o programa em `/usr/lib/versailles`, a extensão em `/usr/share/gnome-shell/extensions`, o ícone e o atalho do menu.

- **Instalar:** `sudo apt install ./versailles_<versão>_amd64.deb`, sair da sessão e entrar de novo. O GNOME só lê uma extensão ao entrar, então até lá vale a antiga.
- **Atualizar:** `LinuxUpdateInstall` baixa o pacote novo e confere assinatura, nome, versão e soma. No clique, o `pkexec` pede a senha na janela do sistema e roda o `versailles-install` como administrador. O app continua aberto, na versão em que estava, até o próximo login.
- **O que o `versailles-install` aceita:** um pacote assinado por quem publica e mais novo que o instalado, ou a volta ao anterior. Ele não confia em quem o chama. O pacote chega pela entrada padrão, com limite de tamanho, e nenhum arquivo ou pasta da pessoa é aberto como administrador. A senha é pedida a cada vez. Quem instala é o `apt`, que resolve o que faltar do sistema, espera até um minuto por outro instalador e nunca remove outro programa.
- **A cópia vem antes da troca.** O `versailles-install` confere se há espaço, refaz o pacote da versão atual a partir dos arquivos dela e o guarda em `/var/lib/versailles/previous-<versão>.deb`. Só então chama o `apt`. A versão está no nome do arquivo, para nunca haver uma sem a outra. Depois da troca nada precisa ser escrito: um disco cheio ou uma queda de luz encontra a volta pronta.
- **Se a versão nova não abre:** ele abre a nova como a pessoa, só para ela dizer a versão (`--update-probe`). Se ela não responde, ou se a instalação para no meio, a anterior volta com a mesma senha. A cópia só sai quando a versão no lugar está inteira e abre. O que parou no meio pode ser pedido de novo. A versão recusada não é baixada outra vez.
- **Três jeitos de voltar.** O instalador volta sozinho, como acima. Se a nova responde mas cai antes de terminar de abrir, três vezes seguidas, a extensão oferece a anterior (`back.js`). E o menu do ícone tem sempre “Voltar à versão anterior” (`way-back.js`), um programa à parte que não depende do app nem da extensão. Os três conferem a cópia antes de pedir a senha.
- **Troca que parou no meio** (queda de luz, instalador encerrado): na abertura seguinte a extensão vê pelo `dpkg` que o pacote ficou pela metade e oferece terminar com a cópia guardada. O `apt` recusa tudo enquanto o `dpkg` está assim; nesse caso o `versailles-install` volta só com o `dpkg`.
- **O que a pessoa lê.** Cada código do instalador tem a sua frase (`LinuxUpdateInstall.refusal(of:)` e `goBack` em `back.js`). “Nada mudou” só é dito depois de perguntar ao `dpkg` o que há no lugar.
- **Os dados da pessoa ficam onde estão, nas duas direções.** A cópia é só do programa. Por isso a versão anterior tem de ler o que a nova gravou: `docs/publicar-versao.md`, "Voltar à versão anterior".
- **Remover:** `sudo apt remove versailles`, que leva também o pacote anterior guardado. O pacote não mexe na pasta de ninguém: configurações, memória e vozes baixadas ficam, e as chaves ficam no chaveiro do sistema.
- **Onde foi testado:** Ubuntu 26.04, GNOME 50, Wayland, 64 bits (Intel ou AMD), em máquinas virtuais.

## Testar sem uma tela

```sh
gnome-shell --headless --wayland-display versailles-0 --virtual-monitor 1600x900
```

Num terminal, o `versailles-linux` não tem o canal e não vê a tela. Para quem compila, copie `Resources/linux/development.js` para a pasta da extensão, ao lado do `extension.js`, e entre de novo na sessão. Com ele, a extensão roda o comando pedido e lhe dá um canal. Esse arquivo nunca vai no pacote. Com `VERSAILLES_SHELL_TRUSTS=<pasta da compilação>/` (a barra no fim conta) no ambiente do shell, isso vale também para a compilação local, e `Open` abre o app dela. `VERSAILLES_RESOURCES=Resources/linux` diz a uma compilação de depuração onde está o `settings.js`. `gjs -m scripts/tests/linux-settings.js` testa essa janela a partir do clone; `scripts/tests/package-linux-test.sh` faz isso também com os arquivos do pacote. `scripts/tests/linux-install-test.sh` ensaia a instalação e a volta com o `dpkg` de verdade, numa pasta que faz as vezes do computador, sem senha e sem instalar nada.

O mesmo arquivo desenha a pílula para uma foto, sem o app e sem mostrar a área de trabalho: `Draw` recebe a cena, a cor da parede e onde gravar o PNG, e responde onde ficou cada peça. A foto que vai para o modelo continua sem a pílula.

```bash
gdbus call --session -d org.gnome.Shell -o /dev/versailles/Development -m dev.versailles.Development.Draw \
  '[["Ask",{"id":"a","summary":"Enviar para Ana?","seconds":20}],1200]' '#ffffff' /tmp/pergunta.png
```

Um teste do `VersaillesRuntimeTests` que grava um ajuste e o lê em seguida pode falhar ao acaso, cada vez um. É um defeito do Foundation no Linux: com muitos `UserDefaults(suiteName:)` criados ao mesmo tempo, 2 a 3% das gravações se perdem. O app usa um só e não perdeu nenhuma em 40 mil. Sozinho, o teste passa.

O microfone tem um teste próprio, num servidor de som à parte, sem aparelho nenhum: não toca nada e não abre o microfone do computador. Precisa de `pipewire`, `wireplumber`, `pipewire-pulse` e `pactl`.

```sh
swift build --build-tests && scripts/linux-sound-test.sh
```

## O que ainda falta

- Provar quem falou em toda frase curta dita por cima de um filme com falas: algumas ficam em dúvida e são ignoradas na conversa aberta. Chamar pelo nome resolve. Tudo isso foi medido numa sala simulada, não com caixa de som e microfone de verdade. Com um efeito de som na frente da saída (EasyEffects e outros), o que toca passa por uma segunda saída, e a resposta é pedida de novo.
- O que o Mac e o Windows têm e aqui ainda não:
  - fazer o pedido enquanto a pessoa ainda fala;
  - na conversa aberta, mandar ao modelo as palavras que podem ser para ele (`mayGoOn`). Aqui elas são ignoradas;
  - nos Ajustes: o teste de chamar pelo nome e “Reduzir ruído”.
- Conferir a foto com o balão de guardar senha do Chrome e com a oferta de restaurar a sessão, no Chrome e no Firefox. Em duas tentativas, eles não apareceram na sessão de teste. A caixa de guardar senha do Firefox foi conferida.
- Outras versões do GNOME, KDE e outras distribuições.
