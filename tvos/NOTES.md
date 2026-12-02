Wersja 3.7.6.

- Odtwarzacz Apple znów trzyma zapas przed sobą: w 3.7.2–3.7.5 stał przy samej krawędzi swojego zakresu (zapas 0 s), więc każda dłuższa cisza dostawcy kończyła się przycięciem – mimo że w liście czekało 8 s obrazu (odtwarzacz nie wchodzi w rezerwę na końcu listy).
- Start kanału od razu we właściwym miejscu: odległość startu liczy rezerwę odtwarzacza (3 odcinki) + zapas. Jeśli mimo to start wypadnie za blisko albo za daleko – jeden przeskok w pierwszych sekundach zamiast minut zmienionego tempa.
- Tempo zmieniane tylko w ostateczności (każda zmiana to nierówny rytm klatek).
- Konta z limitem 1 połączenia: ponowne łączenie dopiero po 5 s ciszy serwera (wcześniej po ok. 2,5 s, a samo ponowne połączenie trwało tu 4–5 s i powodowało przycięcie, choć serwer sam wznawiał nadawanie).
