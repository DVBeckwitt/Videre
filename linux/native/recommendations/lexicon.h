// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2025-2026 Flow | A-EDev
// Lexical tables from Flow Android Client (https://github.com/Flow-Tube/Flow).

#pragma once

namespace videre::ranking::lexicon {

inline constexpr auto lemmas =
    u"gaming=game|games=game|gamer=game|gamers=game|gameplay=game|gamed=game|coding=code|coder=code|"
    u"coders=code|codes=code|coded=code|programming=program|programmer=program|programmers=program|"
    u"programs=program|programmed=program|cooking=cook|cooked=cook|cooks=cook|cooker=cook|songs=song|"
    u"singing=sing|singer=sing|singers=sing|musics=music|musical=music|musician=music|musicians=music|"
    u"technologies=technology|technological=technology|computers=computer|computing=computer|"
    u"computed=computer|drawing=draw|drawings=draw|drawn=draw|painting=paint|paintings=paint|"
    u"painted=paint|painter=paint|animating=animation|animated=animation|animations=animation|"
    u"animator=animation|workouts=workout|exercising=exercise|exercises=exercise|exercised=exercise|"
    u"learning=learn|learned=learn|learner=learn|learners=learn|teaching=teach|teacher=teach|"
    u"teachers=teach|taught=teach|studying=study|studies=study|studied=study|tutorials=tutorial|"
    u"making=make|maker=make|makers=make|makes=make|made=make|reviewing=review|reviewed=review|"
    u"reviews=review|reviewer=review|testing=test|tested=test|tests=test|tester=test|editing=edit|"
    u"edited=edit|edits=edit|editor=edit|traveling=travel|travelled=travel|travels=travel|"
    u"traveler=travel|vlogging=vlog|vlogs=vlog|vlogger=vlog|vloggers=vlog|reactions=reaction|"
    u"compilations=compilation|experiments=experiment|experimenting=experiment|experimental=experiment|"
    u"sciences=science|scientific=science|scientist=science|engineering=engineer|engineered=engineer|"
    u"engineers=engineer|inventions=invention|inventing=invention|invented=invention|animals=animal|"
    u"recipes=recipe|baking=bake|baked=bake|baker=bake|gardening=garden|gardens=garden|"
    u"photographing=photography|photographs=photography|photographer=photography|explained=explain|"
    u"explains=explain|explaining=explain|created=create|creates=create|creating=create|creator=create|"
    u"creators=create|discovered=discover|discovers=discover|discovering=discover|exploring=explore|"
    u"explored=explore|explores=explore|comparing=compare|compared=compare|compares=compare|"
    u"comparison=compare|comparisons=compare|videos=video|channels=channel|episodes=episode|"
    u"movies=movie|documentaries=documentary|podcasts=podcast|interviews=interview|"
    u"challenges=challenge|montages=montage";

inline constexpr auto stopWords =
    u"the|and|for|that|this|with|you|how|what|when|mom|types|your|which|can|make|seen|most|into|best|"
    u"from|just|about|more|some|will|one|all|would|there|their|out|not|but|have|has|been|being|was|"
    u"were|are|video|official|channel|review|reaction|full|episode|part|new|latest|update|hdr|uhd|fps|"
    u"live|stream|watch|subscribe|like|comment|share|click|link|description|below|check|dont|miss|must|"
    u"now|1080p|720p|480p|360p|240p|144p|compilation|montage|reupload|reup|reuploaded|guide|tutorial|"
    u"tips|tricks|hack|hacks|lesson|course|class|session|step|steps|ways|things|stuff|beginner|"
    u"beginners|advanced|intermediate|basic|basics|introduction|intro|everything|anything|nothing|"
    u"something|complete|ultimate|definitive|easy|simple|hard|difficult|free|paid|cheap|expensive|"
    u"first|last|next|previous|prompt|prompts|prompting|amazing|insane|crazy|incredible|unbelievable|"
    u"shocking|exposed|hilarious|youtube|revealed|secret|secrets|honest|truth|proof|finally|use|used|"
    u"using|need|want|know|help|find|look|looking|get|got|getting|give|gave|keep|kept|tell|told|say|"
    u"said|start|stop|try|take|took|really|actually|literally|basically|ever|never|always|every|still|"
    u"also|too|very|only|then|than|well|even|else|did|does|done|doing|why|these|those|here|they|them|"
    u"made|tried|right|gonna|wanna|gotta|honestly|maybe|probably|after|before|over|under|again|once|"
    u"during|while|through|between|against|without|within|until|since|upon|onto|off|above|near|behind|"
    u"across|along|around|among|beside|besides|beyond|inside|outside|toward|towards|despite|unless|"
    u"whether|although|though|because|yet|nor|per|via|any|both|each|few|many|much|other|others|such|"
    u"same|own|our|ours|ourselves|his|her|hers|herself|him|himself|its|itself|she|who|whom|whose|yours|"
    u"yourself|yourselves|theirs|themselves|myself|had|having|should|could|may|might|shall|let|where|"
    u"later|ago|soon|yes|it's|that's|what's|there's|here's|he's|she's|who's|where's|when's|how's|let's|"
    u"i'm|you're|we're|they're|i've|you've|we've|they've|i'd|you'd|he'd|she'd|we'd|they'd|i'll|you'll|"
    u"he'll|she'll|we'll|they'll|it'll|that'll|don't|doesn't|didn't|can't|won't|isn't|aren't|wasn't|"
    u"weren't|haven't|hasn't|hadn't|shouldn't|wouldn't|couldn't|mustn't|ain't|y'all|doesnt|didnt|cant|"
    u"isnt|arent|wasnt|havent|shouldnt|wouldnt|couldnt|thats|whats|youre|theyre";

inline constexpr auto compoundTerms =
    u"train model|train ai|machine learn|deep learn|neural network|train data|fine tune|train network|"
    u"train system|build model|build ai|build network|model train|model ai|model build|react native|"
    u"react component|react hook|react app|react tutorial|react project|build system|build tool|"
    u"build project|run test|run code|run server|run script|design pattern|design system|web design|"
    u"game design|sound design|power plant|plant base|plant based|fire base|fire wall|fire fight|"
    u"spring boot|spring framework|spring board|stream deck|stream lab|stream setup|film make|"
    u"film edit|film score|scale model|block chain|block list|host server|host name|web development|"
    u"web app|web site|net work|net worth|bass guitar|bass boost|bass drop|drum track|sound track|"
    u"race track|lofi hip hop|game laptop|speed run|play through|build guide|build order|craft recipe|"
    u"mine craft";

inline constexpr auto highPacingWords =
    u"compilation|tiktok|tiktoks|highlights|speedrun|trailer|shorts|montage|moments|best of|try not to|"
    u"memes|funny|fails|rapid|fast|quick|minute|seconds|top 10|top 5|ranked|tier list|versus";

inline constexpr auto lowPacingWords =
    u"podcast|essay|ambient|explained|study|meditation|sleep|asmr|relaxing|calm|deep dive|analysis|"
    u"lecture|course|documentary|interview|conversation|discussion|breakdown|walkthrough";

inline constexpr auto expressions =
    u"lofi=lofi|lo-fi=lofi|lo fi=lofi|hip hop=hip hop|hip-hop=hip hop|hiphop=hip hop|standup=standup|"
    u"stand-up=standup|stand up=standup|kpop=kpop|k-pop=kpop|k pop=kpop|jpop=jpop|j-pop=jpop|"
    u"j pop=jpop|jrock=jrock|j-rock=jrock|j rock=jrock|esports=esports|e-sports=esports|"
    u"e sports=esports|esport=esports|e-sport=esports|scifi=scifi|sci-fi=scifi|sci fi=scifi|wifi=wifi|"
    u"wi-fi=wifi|wi fi=wifi|xray=xray|x-ray=xray|tshirt=tshirt|t-shirt=tshirt|t shirt=tshirt|"
    u"email=email|e-mail=email|ebook=ebook|e-book=ebook|rnb=rnb|r&b=rnb|r'n'b=rnb|r n b=rnb|"
    u"drum and bass=drum and bass|drum & bass=drum and bass|drum n bass=drum and bass|"
    u"drum'n'bass=drum and bass|dnb=drum and bass|d&b=drum and bass|rock and roll=rock and roll|"
    u"rock & roll=rock and roll|rock n roll=rock and roll|rock'n'roll=rock and roll|"
    u"rock 'n' roll=rock and roll|diy=diy|d.i.y=diy|do it yourself=diy|ai=ai|a.i=ai|ufc=ufc|u.f.c=ufc|"
    u"nba=nba|n.b.a=nba|nfl=nfl|n.f.l=nfl|ps5=ps5|ps 5=ps5|playstation 5=ps5|ps4=ps4|ps 4=ps4|"
    u"playstation 4=ps4|playalong=playalong|play-along=playalong|play along=playalong|"
    u"tier list=tier list|tier-list=tier list|tierlist=tier list|call of duty=call of duty|"
    u"league of legends=league of legends|legend of zelda=legend of zelda|"
    u"the legend of zelda=legend of zelda|lord of the rings=lord of the rings|"
    u"game of thrones=game of thrones|god of war=god of war|attack on titan=attack on titan|"
    u"sea of thieves=sea of thieves|house of the dragon=house of the dragon";

inline constexpr auto formats =
    u"review=review|reviews=review|reseña=review|análisis=review|análise=review|обзор=review|"
    u"inceleme=review|评测=review|测评=review|点评=review|unboxing=unboxing|déballage=unboxing|"
    u"распаковка=unboxing|开箱=unboxing|reaction=reaction|reactions=reaction|reacting=reaction|"
    u"reacción=reaction|reação=reaction|réaction=reaction|реакция=reaction|tepki=reaction|"
    u"tutorial=tutorial|tutorials=tutorial|tuto=tutorial|tutoriel=tutorial|урок=tutorial|教程=tutorial|"
    u"教学=tutorial|explained=explainer|explainer=explainer|解说=explainer|讲解=explainer|vlog=vlog|"
    u"vlogs=vlog|podcast=podcast|podcasts=podcast|подкаст=podcast|播客=podcast|live=live|livestream=live|"
    u"直播=live|compilation=compilation|compilación=compilation|compilação=compilation|"
    u"подборка=compilation|合集=compilation|混剪=compilation|playalong=playalong|cover=cover|covers=cover|"
    u"кавер=cover|翻唱=cover|remix=remix|remixes=remix|ремикс=remix|混音=remix|gameplay=gameplay|"
    u"геймплей=gameplay|实况=gameplay|walkthrough=walkthrough|playthrough=walkthrough|"
    u"прохождение=walkthrough|攻略=walkthrough|通关=walkthrough|highlights=highlights|resumen=highlights|"
    u"хайлайты=highlights|集锦=highlights|trailer=trailer|teaser=trailer|tráiler=trailer|трейлер=trailer|"
    u"fragman=trailer|预告=trailer|预告片=trailer|interview=interview|interviews=interview|"
    u"entrevista=interview|интервью=interview|röportaj=interview|采访=interview|访谈=interview|"
    u"专访=interview|documentary=documentary|documental=documentary|documentário=documentary|"
    u"documentaire=documentary|belgesel=documentary|纪录片=documentary|asmr=asmr|tier list=tier list|"
    u"versus=versus|vs=versus";

inline constexpr auto functionWords =
    u"en=the and of to in is for on with my you your how what why this that are from was it at an be we i it's don't i'm|"
    u"es=el la los las de del que y en un una por con para como es se su al lo más mi cómo qué pero muy este esta yo tu|"
    u"pt=o os as de do da dos das que e em um uma para com não no na por como mais é eu você seu sua meu minha isso esse essa são ao pra|"
    u"fr=le la les des du de et en un une pour avec est que qui dans sur pas au aux ce cette je tu il elle nous vous mon ma mes c'est comment pourquoi j'ai|"
    u"de=der die das und ist mit den dem ein eine einen nicht ich du wir sie es zu von für auf im auch wie was warum mein meine bei nach aus oder aber|"
    u"it=il lo la gli le di del della che e è un una per con non sono come perché più mi ti ci si nel nella al alla dei delle questo questa ho|"
    u"id=yang dan di ke dari ini itu untuk dengan tidak ada saya aku kamu kita cara apa bisa akan sudah juga dalam pada jadi lagi buat|"
    u"tr=ve bir bu da de ile için ne çok ben sen biz mi mı nasıl neden gibi daha en var yok olan ama şu|"
    u"pl=i w z na się nie do to że jak co jest o po dla od ale czy tak mój moja za przez ten ta jestem|"
    u"cs=v ve z na se je to že jak co do od ale jsem není tak po při k o s můj moje jsou|"
    u"et=ja ei on et kui mis ma sa ta ning oma aga kas väga kõik ka";

inline constexpr auto elisions =
    u"jusqu'|lorsqu'|puisqu'|quell'|quest'|dell'|dall'|nell'|sull'|all'|qu'|un'|l'|d'|j'|m'|n'|s'|t'|"
    u"c'";
}
