Wersja 3.21.0 – poprawki po raportach z 5–6 grudnia.

- Opóźnienie po przerwie u dostawcy: odcinek dla odtwarzacza Apple obejmował całą przerwę (np. 10 s), co na stałe zwiększało odległość od nadawania – do ponad 40 s do końca oglądania. Teraz odcinek kończy się przed przerwą, a dalszy obraz idzie z nieciągłością; odległość od nadawania zostaje taka jak przed przerwą.
- Gdy dostawca zrywa połączenie zaraz po wysłaniu danych, aplikacja najpierw przechodzi na zapasowe źródło z innego konta, a listę HLS dostawcy bierze tylko wtedy, gdy zapasowego nie ma.
- Lista HLS dostawcy: gdy odtwarzacz stoi ponad 8 s (np. po błędzie serwera), aplikacja przechodzi na zapasowe źródło albo uruchamia kanał od nowa. Dotąd obraz mógł stać do końca oglądania, a raport nie pokazywał zacięcia.
