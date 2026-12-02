Wersja 3.7.0.

- Odbiór obrazu i lokalny serwer dla odtwarzacza działają z najwyższym priorytetem systemu – miniatury, okładki i przewijanie list nie mogą już opóźniać obrazu.
- Pomiar prawdziwego zapasu odtwarzacza Apple (znaczniki dat w liście odcinków): w dzienniku i raporcie obok dotychczasowego „zapasu” jest „rzeczywisty”. Na tej podstawie w kolejnej wersji zostanie dostrojona regulacja tempa.
- Po ponownym połączeniu z dostawcą: gdy serwer od razu nadaje nowy obraz (bez powtórki), nic już nie przepada; powtórka starszego obrazu w innym „opakowaniu” jest pomijana do najbliższej klatki kluczowej; powtarzające się tabele strumienia nie gubią już pojedynczych pakietów obrazu.
- Sprawdzanie zajętości połączenia u dostawcy ma limit 1,5 s na pytanie (wcześniej przy awarii sieci kanał potrafił czekać 25 s).
- Cisza serwera w trakcie ponownego łączenia jest liczona jako przerwa u dostawcy – odtwarzacz nie jest już wtedy niepotrzebnie otwierany na nowo.
- Nowy test przy każdym budowaniu: symulacja dostawcy (zerwania, powtórki bajt w bajt i w innym opakowaniu, nowy obraz od razu, skok czasu obrazu) – obraz bez powtórek i bez dziur.
