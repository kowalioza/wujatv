Wersja 2.8.0.

- Najważniejsza poprawka Live TV: po powrocie aplikacji z tła (ekran główny, uśpienie) lokalny serwer, z którego odtwarzacz pobiera obraz, bywał martwy aż do ponownego uruchomienia aplikacji – kanały startowały wtedy po kilkudziesięciu sekundach, bez obrazu lub bez dźwięku, a strona ustawień nie odpowiadała. Teraz serwer jest otwierany na nowo przy każdym powrocie i sprawdzany przed każdym włączeniem kanału.
- Wyjście z aplikacji zatrzymuje odtwarzanie i zwalnia połączenie z dostawcą; po powrocie kanał lub film wznawia się sam.
- Odtwarzacz Apple: nadzór „dźwięk bez obrazu” i „stoi mimo napływu danych” – samoczynne ponowne otwarcie; kanały z przeplotem bez zmian tempa (koniec „grzebienia”), przeskoki trafiają w klatkę kluczową.
- Kanały z przeplotem wracają do odtwarzacza Apple (zmiana z 2.7.2 cofnięta).
- Usunięte rozszerzenie górnej półki (system go nie uruchamiał).
