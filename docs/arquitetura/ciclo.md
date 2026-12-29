# Ciclo em tempo real: desenho da Fase 2

**Data:** 19/12/2026 · **Estado:** implementado; atualizado até 21/12/2026

## Metas

O ciclo junta os módulos num agente que ouve, decide e age enquanto o usuário fala. O usuário pode interromper a qualquer momento.

| Caminho | Do fim da fala à primeira ação | Quando |
|---|---|---|
| Local (FastPath) | ~110 ms, sem rede | comando instantâneo com um único alvo |
| Decisão (Jev, um lote por turno) | ~290 ms | escolha entre alvos, ambiguidade, sim/não |
| Planejador (gerador em streaming) | primeira ação assim que a primeira linha canônica fecha | objetivo aberto, vários passos, texto a compor |
| Parar | ≤ 10 ms até o cancelamento; ≤ 50 ms até o overlay mostrar "interrompido" | voz ("para"), Esc×2, mouse/teclado do usuário |

Os números vêm de `docs/pesquisa/latencia-jev.md` e `docs/arquitetura/fastpath.md`.

## 1. Peças e onde moram

Tudo o que compõe protocolos de plataforma fica no alvo portátil `VersaillesRuntime` (`contratos.md` §2).

| Peça | Caminho | Função |
|---|---|---|
| Planejador | `Runtime/Planner/` | prompt compacto e parser de linhas canônicas em streaming (`planner.md`) |
| Roteador | `Runtime/Routing/` | junta FastPath, Decisão e Planejador num `RouteDecision`; especulação sobre transcrição volátil |
| Coordenador da sessão | `Runtime/Loop/` | máquina de estados, árvore de `Task`, interrupção, ciclo observar → agir |
| Pipeline de voz | `Runtime/Voice/` | sessão de STT, fim de fala (endpointing), interrupção pela fala (barge-in), respostas faladas (TTS) |
| Observador | `Runtime/Observation/` | snapshot de AX e quadro, pré-busca, diff depois de cada ação, invalidação de `@eN` |
| Portão de segurança no ciclo | `Runtime/Loop/` (chamada) + `Core/Safety/` (regra) | toda ação passa pelo gate; a confirmação vai ao overlay e à voz |
| Composição do app | `VersaillesApp/` | liga as peças concretas do Mac, atalho global, ajustes e onboarding |
| Latência ponta a ponta | `bench/LoopLatency/` | mede cada etapa com eventos de tempo no `EventBus` |

## 2. Fluxo de um turno

1. **Acionamento.** Pelo atalho global, pela palavra "Versailles" com o microfone aberto (sessão aberta, `fastpath.md` §1.2) ou por texto.
   - O coordenador passa a `listening`. O overlay faz a gota sair do notch.
   - **Pré-aquecimento em paralelo:**
     - o observador tira um snapshot de AX e liga a captura em fps ativo;
     - o `warmUp()` do provedor de decisão é chamado;
     - a conexão do gerador fica pronta.
   - Nada disso bloqueia a escuta.
2. **Transcrição volátil.** O roteador recebe cada parcial e chama o FastPath sobre ela. A meta é especular, nunca executar:
   - em ~50% do enunciado, "é comigo?", que acertou 17/18 na pesquisa;
   - em ~75%, a rota provável. Se for decisão, o lote de perguntas é pré-montado; se for planejador, o prompt é pré-montado.
   - Ação especulada **nunca** executa antes da transcrição final.
   - **Decisão (19/12/2026):** a fração do enunciado não é medida. Durante a fala não há como saber quanto falta, e estimar por parcial contra final é frágil. Os "50%" e "75%" são heurísticas do roteador sobre cada parcial (rota incerta → pergunta "é comigo?"; rota provável → pré-monta). A voz não emite fração. O parâmetro `utteranceFraction` do roteador fica opcional, para testes e bench, e nenhum produtor o preenche hoje. O reaproveitamento continua exigindo igualdade exata do texto final (RT3b).
   - **Rascunho do planejador (21/12/2026):** quando o reconhecedor marca que a pessoa fez uma pausa (`Transcript.endsSegment`), o planejador já começa a responder. Sem a marca não há rascunho, por mais que as palavras fiquem paradas. São no máximo 2 por fala, somando todos os trechos que rodam com o atalho apertado (`RoutingContext.speech`). No atalho, a parcial é lida como o final será: só ruído ("hum", "ok") fica de fora. Vale também para a rota de decisão, em paralelo com o Jev.
     - **Pílula do atalho:** ela tem microfone próprio, então avisa a sessão ao abrir (`beginPanelSpeech`) e ao desistir (`cancelPanelSpeech`). A abertura lê a tela, sem esperar. As conexões com os modelos já abrem no aperto do atalho (`PressedRouter`), uma vez por aperto; sem chave, nenhuma.
     - **O final manda:** ele sempre lê o áudio inteiro, e o texto da pausa nunca o substitui: um "não" dito baixo passa por silêncio. Nenhum passo do rascunho sai antes dele. Um trecho que roda com o atalho apertado (`runClauseTurn`) faz o próprio plano.
     - **O que espera soltar:** fechar aba, janela ou app, sair e apagar nunca rodam na pausa (`LiveSpeechCoordinator`), para "fecha a aba… não, cancela" não fechar nada.
     - **Quando serve:** mesmas palavras, mesmo histórico, mesmo app, mesma janela, mesmos diálogos e mesma página (`DraftScreen`). A página é a mesma quando o endereço, se houver, não mudou e tudo o que estava escrito nela continua lá, fora das listas. O que conta sozinho ("0:42", "há 2 min", "40%") não é comparado. Na dúvida, descarta. A imagem não é comparada. Pontuação diferente entre as palavras também descarta, menos no fim do pedido e depois da palavra de chamada (`SpokenWords`).
     - **Quando não serve inteiro:** chamada que falhou antes do final é refeita. "Não dá", pergunta ou linha ilegível sobre uma tela que mudou não encerram o turno. Texto ditado sai como no final, ou o passo é cortado (`DictatedText`).
     - **Cada passo** é reendereçado para a tela da frente (`PlannerRoundPolicy.draftCarriedOver`) ou cortado, e aí o app replaneja. Um botão que se repete é conferido pelo texto próprio da linha (`TargetIdentity`); um botão só, ou uma tecla, exige também que os textos das listas continuem lá. Numa lista, a linha também tem de dizer tudo o que dizia, números inclusive. Se só mudou o que conta sozinho (hora, duração, porcentagem, uma contagem como "3 de 10" ou um progresso como "faltam 2"), o passo é cortado uma vez por pedido, e daí em diante isso não é comparado; número que é a pergunta (texto com "?"), uma data ("03/10/2026", "1001/2026") ou o nome do item nunca é perdoado. Num diálogo, tudo o que ele diz fora dos controles tem de ser o mesmo, relógio, contagem e progresso à parte. Um botão de passo (`+`, `−`, "Aumentar") continua valendo quando só os números da linha mudam, ele não sai do lugar e a linha guarda um texto próprio, sem número, que nenhuma outra linha tem: o próprio clique é que muda o número, mas duas linhas com o mesmo nome não se distinguem. O que os controles dizem não basta para reconhecer a linha ou o painel ("Cancelar" há em toda pergunta): havendo outro texto, algum tem de ter ficado; não havendo, e sendo vários os botões iguais, nada em volta pode ter mudado. Tecla ou texto sem alvo exige o foco planejado, até um passo do próprio rascunho mudar o foco de propósito. Depois passa pelo portão de segurança, como qualquer outro.
     - **Nunca começa** com gerenciador de senhas na frente ou foco em campo seguro.
     - **Registro:** `speculation started`, `reused saved-ms=…`, `discarded reason=…`, `cut answer`, `cut text` e `skipped reason=…`, sem palavras da pessoa.
3. **Fim da fala.** O pipeline de voz detecta o fim (endpointing do SpeechAnalyzer mais silêncio) e entrega o `Transcript` final. O roteador decide:
   - **local:** os passos saem do FastPath;
   - **decisão:** um `DecisionRequest` em lote (o `state` define a semântica de todas as perguntas), e a resposta vira passos;
   - **planejador:** o `StreamingPlanParser` emite `PlannedStep` conforme as linhas fecham;
   - **ignorar:** nada acontece; a sessão volta a `idle` ou continua aberta.
   - **Texto pedido por voz (`WritingPlan`, 23/12/2026):** resolvido antes da rota, sem plano e sem rascunho pago.
     - "Escreva um poema", com um campo de várias linhas em foco (120 pontos de altura ou mais; nunca busca, senha nem terminal), é escrito ali pelo modelo de texto, em linha própria. Sem esse campo, segue como qualquer pedido, e a resposta fica na pílula. Se depende da tela ("um resumo desta página", "um resumo do documento", "um título pra nota") ou não diz de quê ("uma conclusão"), diz em que ponto do texto ("no começo da nota") ou pede mais que escrever ("… e envia"), quem planeja é o modelo, avisado do campo (`RoutingContext.plannerHint`). O que ele digita ali também começa em linha própria, a não ser que ele mova o cursor antes.
     - O último texto que o app escreveu ou respondeu fica na memória da conversa (`contratos.md` §6.1). "Escreva nas notas" digita esse texto inteiro. "Maior" e "refaz" põem o novo no lugar dele. "Continua" e "escreva o próximo parágrafo" escrevem depois dele. Com outro app na frente, o planejador recebe o texto inteiro.
     - Do texto do app, vale **o que ficou no campo**, não o que foi digitado: o macOS corrige enquanto se digita (`TypedText`). No fim do turno o campo é relido, de onde o texto começou, e é isso que fica na memória. Quando o app acrescenta algo colado ao próprio texto, os dois passam a ser um texto só. Depois de "desfaz", volta a valer o anterior.
     - Esse texto só dá lugar ao novo se ainda estiver lá, uma vez só, e o Mac confirmar a seleção. Um texto curto, com ou sem quebra de linha, pode ser da pessoa, em outra nota: ele só sai com o cursor ainda logo depois dele. Com uma linha mudada pela pessoa, nada some: o novo vai abaixo. Um texto novo que não chegou ao fim não substitui nada, nem em "encurta" e "resume": vale o motivo que o provedor informa, e uma resposta que acaba sem dizer que acabou conta como cortada.
     - Um texto novo tem o mesmo espaço que o planejador teria para escrevê-lo. Se mesmo assim o modelo parar antes do fim (`GenerationUsage.wasCut`), fica o que veio, a pílula avisa, e "continua" segue na mesma frase.
     - **Texto da pessoa (24/12/2026).** "Corrige o texto", "mais curto", "traduz isso", "make it friendlier" sobre o que ela escreveu: o modelo de texto recebe o que está selecionado, ou o campo inteiro, e a versão nova entra no lugar (`WritingPlan.revise`). Só o trecho que muda é selecionado e trocado, para o resto ficar como está, com negrito e links. Se a versão nova perde parte do texto sem o pedido dizer isso, ela é pedida mais uma vez; se perde de novo, nada muda, e a pílula diz por quê (ver "O que pode sumir", abaixo). Com outro texto selecionado, o do app não é tocado. Com o microfone aberto, a trava pergunta antes. Não vai ao modelo de texto, e segue como qualquer pedido: um texto com o valor de uma senha, de um cartão ou de um documento, pela regra da trava (`WritingPlan.isFreeToLeave`; a palavra sozinha, como em "dinheiro ou cartão", não conta); o que também se diz da letra ou da tela ("maior", "mais claro"); e "traduz isso" ao lado de uma mensagem para ler. Acima de 8.000 caracteres, o app pede para selecionar um trecho.
     - **O que pode sumir (24/12/2026).** Quem manda é o verbo do pedido (`TextIntent`): "corrige o resumo" corrige, e não encurta; "não encurta, só corrige" e "troca menor por maior" também não. Encurtar o texto não tem conferência, mas "encurta a última frase" tem: o resto fica. Numa correção não some frase nem item de uma lista dita em linha; numa tradução não some linha, nem coisa de uma lista de quatro ou mais dita numa frase. Ao corrigir, mudar o tom ou acrescentar, cada linha é procurada pelas palavras que só ela tem ("Caio", "15h"), porque as linhas de uma lista se parecem. Uma palavra escrita de outro jeito ("reuniao", "reunião") é a mesma, e uma linha toda em outras palavras vale se estiver no lugar da antiga (`TextChange.loses`). O que o modelo põe em volta da versão nova ("Aqui está o texto corrigido:", aspas, ```` ``` ````) sai antes da conferência, quando o texto não o tinha e a pessoa não o pediu (`BareText`).
     - **Outra nota (24/12/2026).** Com outro texto no campo em foco, "corrige o texto" e "escreve mais" são sobre o que está ali. O texto que o app escreveu em outra nota não é digitado nela, nem vai ao modelo por causa do pedido. Quando quase tudo dele está no campo, mudado pela pessoa, continua sendo ele. Poucas palavras, que qualquer nota pode ter, só são dele onde foram digitadas ou com o cursor logo depois. Com o campo vazio, vale o último texto, como antes.
     - **Uma parte do texto (24/12/2026).** "Troca o título pra Maré", "apaga a última estrofe", "troca amanhã por sexta", "não é equipe, é fornecedores", "tira o café" e "põe o título Compras" seguem o mesmo caminho, sobre o texto do app ou o da pessoa, e só essa parte muda (`WritingRequest.isOfAPart`). As palavras a trocar têm de estar no texto. O título é da nota inteira, não da linha ditada no meio dela. Poucas palavras que o modelo acrescenta a um texto que já estava lá são parte dele: o "mais curto" seguinte é do texto todo. Depois da troca, o cursor volta para onde a pessoa o tinha.
     - **Arrumar uma lista e pôr algo nela (24/12/2026).** "Põe um embaixo do outro", "em ordem alfabética" e "bota macarrão no final" são feitos no próprio Mac, com as palavras que estão no texto, sem modelo (`ListInText`, `TextLayout`). O texto inteiro é escrito uma vez, e "volta como estava" desfaz. A lista é a do cursor; com ele fora de todas, a única que há, a não ser que ele esteja em linhas soltas da pessoa, que também podem ser uma lista. "No final da nota" é o fim do texto, e só é o da lista quando a nota é aquela lista e o título dela. "No final", sozinho, é o da lista com o cursor nela, ou quando abaixo dela só há uma despedida e uma assinatura. Uma lista que o app escreveu é trocada onde está, com o cursor em qualquer lugar e com o que a pessoa escreveu em volta, e continua sendo dele (`WritingPlan.isOf`); se o texto mudou nesse meio-tempo, nada é digitado. Uma assinatura, uma despedida e linhas curtas soltas nunca são lista. Na dúvida de qual é a lista ou de quais são os itens, o texto inteiro vai ao modelo de texto, como "deixa mais formal", e o que ele devolve não entra se faltar um item ou se um deles mudar de nível. Sem lista nenhuma, "bota macarrão no final" segue como qualquer pedido. Dá para pôr uma coisa atrás da outra, e a partir da segunda "e café também" basta; sem o nome, só até 20 s depois. Numa lista que o app escreveu, o texto continua sendo dele. Se já está daquele jeito, nada é digitado e a pílula avisa.
     - **O que o planejador escreve num campo com texto** passa por `ExistingTextProtection.place`: a versão nova do texto entra no lugar da velha; outro texto vai abaixo; um título vai para a primeira linha; o que perde parte do texto, ou uma figura no meio dele, não entra. Texto que só acrescenta entra onde está o cursor, sem colar na palavra ao lado, e numa lista ganha linha própria. O que está selecionado só sai se a pessoa pediu para trocar; um ditado entra depois da seleção. O motivo de uma recusa vai na nota da rodada seguinte, e o modelo tenta de outro jeito. O que pode ter vindo do alto-falante não toma o lugar de nada.
     - **Volta como estava (24/12/2026).** Antes de cada passo que pode mudar um texto, a sessão lê o que está no campo, e lê de novo depois. "Volta como estava", logo em seguida, põe o texto anterior no lugar, sem modelo e sem pergunta: só sai o que o próprio app pôs ali. Uma troca por vez; "volta o primeiro" vai ao começo. O que a pessoa escreveu em volta depois da troca fica. Se ela mexeu no meio do trecho trocado, se há uma figura nele ou se o texto é outro, nada é trocado aqui, e o pedido segue como qualquer outro. O texto é outro quando está em outra janela ou página, ou quando já não tem quase tudo o que a troca deixou; "desfaz tudo" é só do texto que está aberto. Um rascunho apagado só volta à mesma caixa, na mesma conversa, e as linhas dele voltam com ⇧Return, que não envia. O texto volta sem o negrito e os links do trecho trocado; "desfaz" sozinho é ⌘Z, que os mantém.
     - **Return do planejador.** Depois de preencher um campo de uma barra (tamanho da letra, nome, busca), o Return só sai se o foco ainda é aquele campo. Num texto, nunca sai por cima do que está selecionado.
     - **Encurtar, traduzir, corrigir e mudar o tom é ação.** Quando o modelo de texto não pode fazer (figura no texto, seleção desconhecida, foco em outro campo, título de uma página), o planejador recebe a dica do momento (`WritingPlan.hint(toChange:in:)`): o que mudar, com o texto do único rascunho à vista. Um texto que ninguém pode editar é respondido na pílula.
     - A ordem não vira texto: "escreve pra ela que eu chego tarde" é o modelo que escreve (`DictatedWords`), "chama de Viagem" dá o nome "Viagem", e "vírgula" ditado vira o sinal (`WordsToWrite`).
     - "Escreve mais" e "escreve de novo" nunca são digitados como texto. Sem nada para continuar, a pílula pergunta sobre o quê, ou diz que não achou o texto.
     - "Refaz" ouvido como "e faz" ou "re faz" vale como "refaz" nos 2 minutos depois de um texto do app, e só quando é a fala inteira.
     - Uma desculpa ou uma pergunta do modelo ("Não recebi o texto. Cole aqui…") nunca é digitada: vai para a pílula (`WritingExcuse`). O começo do texto espera até deixar de parecer uma; um poema ou uma lista não esperam.
     - Sem o nome e sem o atalho, a fala pode ser de alguém na sala. "Continua", "menor" e "faz de novo" se dizem de qualquer coisa, então só são do texto do app até 20 s depois dele. O que diz o texto ou o lugar ("continua o poema", "escreve mais nas notas") vale os 2 minutos. Depois dos 20 s, a fala que só podia ser do texto do app termina em silêncio, sem perguntar a nenhum modelo (`RecentConversation.isForSomebodyThere`). Se a tela tem outra coisa para ela, como um vídeo pausado para "continua" ou uma página para "traduz isso", ela segue como qualquer pedido. A que só se diz de um texto ("corrige isso") ainda pode ser do texto da pessoa: ela vale para o que está no campo, e a trava pergunta. Trocar um texto do app inteiro, sem o nome e sem o atalho, também pergunta. A pílula mostra o que sai e o que entra, e a voz só lê o que entra.
     - "Faça uma lista maior", com só um poema na conversa, não mexe no poema: a lista vai abaixo.
     - Um pedido que é de outra coisa na tela segue como qualquer outro (`WritingPlan.isOfTheScreen`), e o planejador não recebe o último texto: "resume esse e-mail" depois de um poema, "traduz o texto da página", "corrige o texto" num documento da pessoa, "continua" com um player ou um botão "Continuar" na tela, "adiciona mais um" numa loja. O texto guardado tem o nome do que o pedido deixou, não do que ele apontou: "resume esse e-mail" deixa um resumo, e "traduz esse e-mail", logo depois, ainda é o da tela. Com a pessoa ainda no campo onde o app escreveu, é do texto do app.
     - A quebra que separa o texto novo do que já estava lá é digitada como a tecla Return, e a trava vê só o texto. Por isso ela só é usada onde um Return passaria sem pergunta (`StepGate.lineBreaks`). Numa caixa baixa, numa conversa e num campo de página que não é um documento, vira um espaço.
     - **Quebra de linha no texto da pessoa.** Uma correção nunca aperta Return onde ele poderia enviar, então a pergunta também não fala dele: ela mostra só o trecho que vai ser digitado (`ActionStep.typed`). Onde Return só quebra a linha, ele é a tecla. Nos outros lugares, um texto que já tem linhas recebe Shift+Return. Numa caixa com uma linha só, nada diz qual tecla quebra a linha ali: o texto novo só entra se o campo aceitar tudo de uma vez, sem tecla. Senão, ele fica na pílula para copiar, e o campo e a seleção ficam como estavam.
     - Onde um texto com quebra de linha é perguntado, o ciclo espera o texto inteiro e a pergunta é uma só. Nos outros lugares ele é digitado conforme chega.
     - Um ditado ("escreva obrigado") logo depois de um texto do app começa em linha nova, se o cursor ainda estiver no fim dele.
   - **Item novo em qualquer app (24/12/2026):** "cria uma nota com o título X e escreve um poema" é feito por passos locais, com qualquer app na frente. O lugar é escolhido antes do ⌘N ([`fastpath.md`](fastpath.md) §3.9).
     - **Sem o modelo para abrir nem para criar.** Só com título, nenhuma chamada. Com um texto a escrever, uma, pedida enquanto o app abre. Com fala que pode ter saído do alto-falante, ela só é pedida depois que a trava deixou o primeiro passo.
     - **A pílula** diz "Abrindo as Notas…". Um app já aberto tem 3 s para vir para a frente, e um fechado tem 8 s. Se não vem, o ⌘N não é mandado.
     - **Nunca na nota de antes.** Antes da primeira letra, o campo em foco tem de ser o do item novo: no app que recebeu o ⌘N, e vazio ou só com o que este pedido digitou. A tela é lida de novo por até 1,5 s. Se isso não se confirma, nada é digitado: o texto vai inteiro para a pílula, que diz que o item não abriu. Vale também para o que o modelo quiser digitar num pedido de nota nova (`openItemWriteRefusal`).
     - **Um documento** pode abrir numa escolha de modelos. Aí quem segue é o modelo, que vê a tela.
     - **Outro app na frente** no meio do caminho encerra o pedido com um aviso. Nada é digitado nele, e o nosso não volta por cima. Isso é visto antes de cada pedaço do texto.
     - **Trechos com o atalho apertado:** "cria uma nota" pode rodar antes de a pessoa dizer o resto. O que o trecho criou ou abriu fica guardado para o resto da mesma fala (`SpokenPart`), e só para ela. Se a pessoa se cala por 20 s, o trecho seguinte é outro pedido. Só o silêncio dela conta: nem o tempo que o Mac levou para criar, nem o que ela levou falando.
4. **Cada passo**, em ordem:
   1. Validação: `Action.validate()`, e cada `@eN` precisa existir no snapshot vigente.
   2. `SafetyGate` decide entre três saídas:
      - **permitir:** segue;
      - **confirmar:** estado `awaitingConfirmation`; a pílula mostra o resumo redigido e a voz pergunta. A resposta vem por clique físico (no painel) ou por voz ("sim"/"não"; vale para qualquer pergunta com o computador em silêncio ou com a voz provada na sala: `AnswerGate`, `QuietWatch`). Num pedido feito com o atalho, o microfone abre só para essa resposta e fecha com a pergunta; num pedido digitado, não abre. Expirar equivale a "não";
      - **bloquear:** fala o motivo curto; o turno termina.
   3. `ActionExecutor` executa (estado `acting`). O overlay realça o alvo e mostra o cursor fantasma.
   4. `ActionJournal` registra.
   5. O observador re-observa: novo snapshot, mais o diff do quadro quando o passo mexe na tela. As referências `@eN` antigas ficam inválidas.
5. **Ciclo do planejador.** Para tarefas de vários passos, o planejador segue em iterações observar → agir:
   - com o snapshot novo e o histórico curto, até `done`, até `ask "…"` (que vira pergunta falada e reabre a escuta) ou até o limite;
   - o limite padrão é de 12 passos e 90 s por turno; ao atingi-lo, o agente fala e para.
   - **Abriu o que foi pedido, acabou (24/12/2026).** Um pedido de uma coisa só da tela ("abre o segundo vídeo", "clica no link do edital") é um clique (`AskedHere`). Quando ele abre a página ou o tocador, o turno termina, sem outra rodada. Uma caixa por cima de uma página nova também é a coisa aberta. Se nada mudou, a tela é relida e há uma rodada a mais, só uma. "Assiste", "roda" e "quero ver" pedem mais: com o vídeo parado à vista, ainda falta tocar.
   - **Visto feito, acabou (26/12/2026).** A resposta do modelo muitas vezes acaba no último passo, sem `done`, e a rodada seguinte só servia para ouvir essa palavra. Quando a gramática local entende todas as partes do pedido e cada uma foi vista feita (`SeenDone`), o turno termina ali. As partes antes da última são programas e endereços abertos, e o último deles tem de estar na frente: o programa pedido, ou um navegador no endereço pedido. A última é um texto dito palavra por palavra e com os mesmos sinais, e lido de volta no único texto da tela (um documento pode ter também o título; uma página, nenhum outro campo), uma conta dita sem pergunta, fechada com "=" ou Return, cujo resultado apareceu no programa em que ela foi digitada, um clique no que foi dito pelo nome, conferido como em `AskedHere`, ou uma rolagem até o fim. O modelo continua sendo perguntado quando o texto é outro ou não foi lido de volta, quando havia mais de um campo, quando o endereço levou a outro, quando há uma folha aberta, uma página carregando, uma tela que não foi lida até o fim ou outro programa na frente, quando nada mudou na tela e quando sobra uma parte que a gramática não entende.
   - **O próximo passo pode ser pensado enquanto o programa abre (26/12/2026). Desligado.** Depois de um clique ou de um texto, a rodada seguinte já é pedida enquanto a tela assenta. Depois de abrir um programa, só com `asksWhileOpening` (`NextRoundAhead`), que vem desligado: no app de verdade, nas 12 vezes medidas, a janela ainda mudou depois da leitura adiantada, e a chamada foi jogada fora. Ligado, vale o que segue:
     - Ela só é pedida quando o programa aberto está na frente e a janela dele já tem algo próprio: os botões, o nome e os menus da janela não contam, e uma tela carregando também não. Senão, espera-se como antes. O observador entrega uma leitura só por espera: a primeira em que a janela parece inteira ou, nas janelas que levam a espera toda, a primeira que mostra a mudança; se o programa ainda não estava pronto nela, a rodada também espera.
     - Pensar antes não alonga a espera: ela acaba quando o programa está pronto (`readOnceReady`), com a resposta já pedida ou não. Se a janela fica pronta antes da resposta, a rodada espera por essa mesma resposta e não pede outra.
     - Pensar não é fazer: a resposta fica guardada até a tela ser conferida. Se a tela conferida é outra, a resposta é descartada e a rodada é pedida de novo.
     - O rascunho da fala e a rodada adiantada nunca pedem a mesma coisa: um é a primeira rodada, a outra já leva o passo feito. As chamadas jogadas fora contam juntas (`WastedCalls`): perdidas duas no mesmo pedido, nada mais é adiantado nele. A que serve não conta, porque toma o lugar de outra. Enquanto um pedido roda, nenhuma fala começa rascunho.
     - Fica de fora o que demora muito mais que a espera (abrir um endereço) e o texto que o app escreve direto no item novo, sem rodada.
   - **O plano inteiro na primeira resposta, com alvos pelo nome (26/12/2026, desligado).** Só para desenvolvimento, com `VERSAILLES_NAMES_AHEAD=1`. Depois de um passo que troca a tela, o modelo pode continuar com `click "NOME" papel` ou `type "TEXTO" "NOME" papel` (`StepByName`), sem ter visto a tela nova.
     - O app procura o nome na tela que veio. Só vale nome igual (maiúsculas e acentos não contam), do mesmo papel, num elemento só, ligado e à vista; um texto só entra num campo vazio, e o que liga e desliga nunca é apertado sem o estado à vista; e só na tela esperada (`NamesAhead`): a do programa ou do endereço aberto, mudada pelo passo anterior, lida inteira, sem pergunta por cima e sem estar carregando.
     - Nada que o portão pudesse perguntar roda assim, nem quando a pessoa pediu (`StepGate.runsUnseen`): enviar, comprar, apagar, publicar, senha. Vale também para o que vem depois de um passo por nome: teclas e texto só seguem na tela esperada, e um número (`@e7`) ou uma linha depois de outra que não se leu não seguem. O que passa ainda é julgado de novo, como todo passo, na hora de rodar.
     - Se algo falha, o resto do plano é jogado fora e o modelo é consultado já vendo a tela.
     - O `done` escrito antes de ver a tela só encerra se o app viu o efeito do último passo, e nunca num pedido do que o portão pode perguntar (enviar, comprar, apagar, fechar…), que não roda às cegas. Perguntas, respostas e recusas sobre uma tela que ninguém viu não chegam à pessoa.
   - **O `done` com uma parte por fazer na página nova (27/12/2026, #825).** Em "abre a loja e clica em Continuar", o modelo pode mandar os passos que abrem a página e o `done` numa resposta só, sem ver a página. O app separa as partes do pedido (`LaterPart`) e só conta como tentativa de uma parte o que foi feito depois que a tela virou outra. As teclas da barra de endereço, a aba nova, o link e o endereço aberto são o caminho, nunca a parte seguinte.
     - Se sobra uma parte, o modelo é consultado mais uma vez, já com a tela nova. Cada parte tem no máximo uma rodada dessas. Se ela continua por fazer, a pílula diz que não terminou e o que faltou.
     - Nessa rodada o app não abre a mesma página de novo e não repete envio, compra ou exclusão.
     - Um controle sem nome já acionado neste pedido também não é acionado de novo nessa rodada: o mesmo identificador, o mesmo lugar ou o mesmo tamanho na mesma janela e papel contam como o mesmo controle, mesmo que a tela tenha sido relida com outro número.
     - "Abre o Safari e o Notas" são duas partes quando o primeiro é um programa ou site conhecido e o outro também é, ou tem artigo próprio. "Abre faturas e pagamentos" é uma só.
     - Em "toca Queen e aumenta o volume", o app vê primeiro se está tocando (`PlaybackRequest`) e depois se sobrou uma parte. O que abriu a mídia não conta para ela, e o volume só conta se alguém mexeu nele.
     - Não há consulta a mais em pedido de uma parte, quando todas foram feitas, nem quando a parte só espera ou olha, ou vale só "se" algo aparecer.
   - **Quem apontou para a tela não sai dela, quando é certo que apontou.** Com posição, "esse", ou um nome que está na página, um passo do modelo que abre endereço, pesquisa, troca de aba ou de app não roda. Na primeira vez o modelo é avisado e ganha uma rodada; na segunda o turno termina, e a pessoa ouve o que ficou por fazer. O endereço escrito na tela, ou dito na última resposta, pode ser aberto, e o campo de busca da própria tela pode ser usado até a coisa abrir.
     - Na dúvida, o pedido segue como qualquer outro: sobra uma palavra que nada ali tem ("esse artigo em português"), o lugar foi dito ("na outra aba, …", "numa aba nova"), a coisa é da pessoa ("o meu e-mail"), é uma posição entre as de alguém ("o último vídeo da Ana"), ou é "isso" logo depois de uma resposta.
     - Conversa, mensagem e e-mail com nome só contam numa linha de conversas ou de mensagens que seja daquela pessoa. Foto com nome não conta.
     - A tela que vale é a de quando a pessoa falou, antes de o app levar o ponteiro a um vídeo.
   - **Tocar se prova pelo som ou pela vista** (`PlaybackRequest.isSeenToPlay`), quando nada tocava antes: um botão de pausar que não estava lá, o tempo ou a barra andando entre duas leituras, ou o texto do próprio tocador. Numa página que abriu, o botão tem de estar no vídeo principal, e não num anúncio ao lado. A primeira prova encerra. Se abriu e nada mostra o vídeo parado, o turno termina quieto; sem tocador na tela ainda, há uma segunda espera antes. Com outro som antes, vale só o que já valia.
   - **Conferir não pergunta.** Numa rodada pedida só para ver se tocou, um passo que pediria confirmação é pulado, e o turno termina.
6. **Resposta.** Uma frase curta falada no fim, ou quando há algo a dizer. Ela respeita o modo silencioso, que vem ligado até a pessoa escolher, e para na hora se o usuário falar.

## 3. Concorrência e interrupção

- O coordenador é um `actor`. Cada turno é **uma** `Task` raiz com filhas estruturadas: roteamento, geração, execução e fala.
- **Interromper = cancelar a raiz.** A interrupção chega:
  - pelo Esc×2 (detector vivo durante a sessão);
  - pelo mouse ou teclado do usuário (eventos não sintéticos), a não ser que a pessoa desligue isso nos Ajustes (`StopOnUserInput`, lido a cada evento pelo detector que o coordenador e o executor usam);
  - pela voz;
  - pela UI;
  - pelo `SafetyGate`.
- O cancelamento cooperativo já existe no executor, no gerador e na fala. A limpeza crítica, como o mouseUp, roda fora do cancelamento.
- **O mouse não age no lugar errado**, com essa parada ligada ou desligada. Um clique num ponto sem elemento lido só sai com o app da frente e a janela sob o ponto iguais aos de quando o passo foi julgado (sem essa anotação, o executor não clica); antes disso o executor traz o app de volta, e se não der, para com o motivo. Um arraste confere o destino de novo antes de soltar: se outra janela está lá, é cancelado (Esc, volta à origem) e a pessoa ouve o motivo. A janela que o próprio arraste move ou redimensiona pode ficar sob o ponteiro.
- **Uma troca de texto entra inteira.** Quando a escrita é por teclas, a primeira tira o texto de antes. Dali em diante, um "pare" espera a última, que vem logo depois, e o pedido termina ali. Um pedido novo também só começa depois dela (`ChangingText`). Se o app da frente ou o campo em foco mudar, a digitação para na hora, e a pílula diz como trazer o texto de antes. Texto novo, que não tira nada, para onde estiver.
- Um enunciado novo endereçado durante um turno ativo cancela o turno anterior (barge-in), **exceto** "sim"/"não" quando há confirmação pendente.
- Depois de uma interrupção:
  - estado `interrupted` por ~1,5 s, depois `idle`;
  - o diário guarda tudo;
  - "desfaz" no turno seguinte usa as estratégias de undo do diário.
- **Nunca há duas ações de entrada ao mesmo tempo.** A execução é serial; só observação e rede rodam em paralelo.
- **Semântica de parada da voz (decisão de 19/12/2026):**
  - `VoicePipeline.stop()` encerra tudo: escuta, STT **e** a fala em curso (cancela o TTS e para o playback).
  - `stopSpeaking()` para só a fala; a escuta continua (é o caminho do barge-in).
  - Cancelar a `Task` de quem chamou `speak()` para o playback. A fala é trabalho estruturado, não `Task` solta.
  - Em qualquer desses caminhos, `speechFinished` sai **exatamente uma vez** por fala iniciada, inclusive quando interrompida.
  - Parar fala é rápido: a meta de Stop ≤10 ms vale para o playback.
- **Final do STT (decisão de 19/12/2026):** a sessão de STT garante que `finishInput()` só retorna depois de emitir o transcript final, ou depois de fechar o stream sem final. O `VoicePipeline` não usa espera fixa: aguarda `finishInput()` e drena o stream antes de declarar o fim do enunciado.
- **Geração do turno (decisão de 19/12/2026):**
  - Todo efeito depois de um `await` (falar, publicar estado, mexer em observação, token ou turno) confere antes se a geração do turno ainda é a ativa. Se não for, o efeito é descartado.
  - Abrir a escuta (`beginListening()`) começa uma geração nova. Se outro pedido entrou enquanto ela esperava, ela não abre e
    devolve `false`. Quem fala com o atalho espera em `whenTheRequestEnds()`, com a fala guardada em `SharedMicrophone`
    (`holdBegins()` até `theHoldIsNext()`), e os outros avisam a pessoa.
  - Apertar o atalho de novo para o pedido em curso e já ouve: a fala que esperava e a nova viram um pedido só. Uma fala solta há
    mais de 30 s não roda sozinha: a pílula mostra o que ouviu e pergunta (`LateRequest`). Se surge uma pergunta, a fala que
    esperava não a responde, e a pessoa é avisada quando tudo acaba.
- **Coordenador de uso único (decisão de 19/12/2026):**
  - Depois de `stop()`, o `SessionCoordinator` não volta a funcionar. Cada sessão cria um coordenador novo (`SessionAssembly.makeSession`).
  - Um `start()` depois de `stop()` é recusado e registra `SessionCoordinatorStartError.alreadyStopped` em `startError`. Não lança erro, para não mudar a assinatura usada pela `AppComposition`.
  - Se um dia alguém precisar reiniciar a mesma instância, essa recusa tem de virar erro lançado, com log.

## 4. Estados

`idle → listening → thinking → acting ⇄ awaitingConfirmation → idle`

`interrupted` e `error` podem vir de qualquer estado. O coordenador publica `stateChanged` no `EventBus`, e o overlay e o ícone da barra de menus só refletem esse estado.

## 5. Observabilidade e latência

- Cada etapa publica um evento com tempo monotônico:
  - acionamento;
  - primeira parcial;
  - especulação;
  - fim da fala;
  - rota decidida;
  - primeira linha do planejador;
  - gate;
  - início e fim da ação;
  - snapshot novo.
- O `bench/LoopLatency` reproduz turnos com áudio de arquivo e apps de teste, e mede p50/p95 de "fim da fala → início da primeira ação" por caminho.
- Logs passam pelo `Redactor`. Nenhum texto do usuário vai para disco fora do que o diário já permite.

## 6. Fora do escopo da Fase 2

- MCP, modos Padrão/Rápido e avaliação estilo OSWorld: Fase 3.
- Tool calling nativo dos geradores: só se o planejador por linhas canônicas mostrar limite real.
