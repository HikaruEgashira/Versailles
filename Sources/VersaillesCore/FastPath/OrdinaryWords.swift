extension CommandGrammar {
    /// The commonest words of two to six letters in Portuguese and English. Nearly every one is close to the name of
    /// some application ("se" to Senhas, "all" to Mail), so it opens only one that is called so.
    static let ordinaryWords = Set(portugueseAndEnglish.split(whereSeparator: \.isWhitespace).map(String.init))

    /// The application called `word`: by its name, by an alias, or in the singular or the plural ("foto" is Photos)
    /// when that is also the application the resolver takes the word for.
    func applicationCalled(_ word: String) -> FastPathApplication? {
        guard let appResolver else { return nil }
        if let app = appResolver.application(wholeNamed: word) { return app }
        if let alias = effectiveAppAliases[word], let app = appResolver.resolveApplication(named: alias) { return app }
        let other = word.hasSuffix("s") ? String(word.dropLast()) : word + "s"
        // Before the sentence is over only the name as written: "open map" may be the start of "open mail".
        guard !isByNameOnly, let app = appResolver.resolveApplication(named: word),
              appResolver.application(wholeNamed: other)?.bundleID == app.bundleID else { return nil }
        return app
    }

    private static let portugueseAndEnglish = """
        de que um no se na os do da em por mais as ao ou seu sua ja eu tu ele ela nos eles elas me te lhe meu minha teu mil
        tua nosso nossa dele dela esse essa este esta isso isto aquele aquela qual quem como quando onde porque pois mas
        nem so tambem muito pouco todo toda tudo nada algo alguem cada outro outra mesmo mesma tal tanto quanto ser
        estar ter haver fazer ir ver dar saber poder dizer vir querer ficar sao era foi vai vou tem tinha tive fez faz
        feito dei deu diz disse vi viu vem veio fui fomos foram sou somos seja fosse sera seria pode pude quero quer
        quis sei sabe soube fica fiquei vamos vao indo sido estou estao estava estive temos tendo tido ha houve sobre
        entre depois antes agora hoje ontem amanha sempre nunca ainda aqui ali la ca bem mal sim nao talvez quase apenas
        ate desde sem com para pra pro pela pelo num numa dum duma aos das dos nas uns umas ante apos contra ora logo
        entao assim alem atras acima abaixo dentro fora perto longe cedo tarde junto certo errado dia ano vez vezes
        coisa casa homem mulher vida tempo mundo parte lugar caso ponto forma pais mes hora obra lado noite agua pai mae
        filho filha irmao irma avo tio tia amigo amiga gente povo nome terra cidade rua bairro campo praia mar rio ceu
        sol lua chuva vento fogo ar luz cor som voz mao pe olho boca nariz orelha braco perna dedo cabeca corpo peito
        costas pele sangue osso dente lingua cabelo rosto face testa joelho ombro pulso unha porta janela mesa cama sofa
        banho sala quarto copa chao teto muro parede vaso prato copo faca garfo colher pano roupa calca blusa saia meia
        sapato bota chapeu bolsa mala saco caixa lata tampa chave corda fio papel folha livro lapis caneta carta selo
        nota conta valor preco custo venda compra loja banco moeda ouro prata ferro aco pedra areia barro lama po gelo
        vapor fumo gas oleo leite cafe cha suco vinho pao bolo doce sal acucar arroz feijao carne peixe frango ovo
        queijo fruta maca uva pera manga limao coco milho trigo soja mel sopa molho massa pizza lanche jantar almoco
        comida bebida fome sede sono sonho medo raiva amor odio paz guerra luta briga jogo bola time gol atleta salto
        danca canto canta filme cena ator atriz teatro circo festa feira show arte foto video tela radio tv jornal texto
        letra frase verso poema conto lenda mito fato ideia plano meta alvo fim meio inicio topo base fundo borda centro
        volta giro passo trilha rota via ponte tunel porto navio barco canoa remo vela ancora carro moto onibus trem
        metro taxi aviao piloto voo mapa guia placa sinal pista roda pneu motor freio vidro farol buzina posto vaga
        multa taxa juro renda lucro perda ganho gasto divida cheque cartao pix boleto recibo fatura saldo senha site the
        be to of and in that have it for not on with he you at this but his by from they we say her she or an will my
        one all would there their what up out if about who get which go when make can like just him know take people
        into year your good some could them see other than then now look only come its over think also back after use
        two how our work first well way even new want any these give day most us is are was were been has had did does
        said says got made went goes came saw seen knew took taken found find gave given tell told call called try tried
        ask asked need needed feel felt become became leave left put mean meant kept let begin began seem help helped
        talk talked turn turned start showed hear heard play played run ran move moved live lived hold held bring write
        wrote sit sat stand stood lose lost pay paid met learn change lead led watch follow stop speak spoke read spend
        grow open opened walk win won offer love appear buy bought wait serve die send sent expect build built stay fall
        fell cut reach kill remain man woman child world school state family group hand part place case week number
        night point home water room mother area money story fact month lot right study book eye job issue side kind head
        house friend father power hour game line end member law car city name team minute idea kid body info parent
        others level door health person art war party result reason girl guy moment air force order foot boy age policy
        market sense nation plan death course behind local six among must might may shall should ought very still too
        here where why while again each every both few more much many such own same next last long great little old big
        high small large early young public bad able best better sure free true false full half whole real hard easy
        strong weak hot cold warm cool dry wet fast slow short tall wide thin thick deep low light dark heavy soft loud
        quiet clean dirty nice fine okay yes yeah hi hey hello bye thanks please sorry dear sir miss mr mrs dad mom son
        sister wife baby aunt uncle cousin three four five seven eight nine ten eleven twelve twenty thirty fifty dozen
        pair double single once twice red blue green black white gray grey brown pink gold silver yellow orange purple
        dog cat horse cow pig bird fish bear lion tiger wolf snake frog bee ant fly mouse rat duck hen goat sheep deer
        fox food meat bread rice egg milk tea coffee juice beer wine salt sugar fruit pear grape lemon lime melon corn
        wheat bean soup sauce cake pie meal lunch dinner snack drink eat
        """
}
