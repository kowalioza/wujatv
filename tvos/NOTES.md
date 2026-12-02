Wersja 3.8.0.

- Kanały z rzadkimi klatkami kluczowymi (co 5–10 s, częste u nowych kont) grają przez VLC: start w ułamku sekundy i małe opóźnienie. Odtwarzacz Apple startował na nich do 9 s i trzymał się 20–30 s za nadawaniem („za blisko nadawania”). Wybór zapamiętywany dla kanału.
- Klatki kluczowe rozpoznawane także przy bardzo długich nagłówkach (do ok. 2 KB) – krótsze odcinki i szybszy start na pozostałych kanałach.
- Konta, które w API długo pokazują stare połączenie jako aktywne, choć nowe przyjmują: aplikacja się tego uczy i przy zmianie kanału czeka najwyżej 1,2 s zamiast 4 s.
- Kanał, który nie odpowiada: przełączenie na zapasowe źródło po czasie zależnym od tego, jak szybko konto zwykle odpowiada (4,5–8 s zamiast zawsze 8 s).
- Wydarzenia: źródła ze wszystkich kont – kanały pozostałych kont są dopasowywane do meczów i transmisji, na liście wyboru z dopiskiem „konto …”, odtwarzane przez swoje konto (także przypomnienia). Przy równej jakości pierwszeństwo ma bieżące konto.
