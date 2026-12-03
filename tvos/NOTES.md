Wersja 3.16.0 – krótsze przerwy (punkty 1 i 2 planu).

- Szybkie wznowienie: gdy dostawca po przerwie znów wysyła obraz, a odtwarzacz nadal stoi, aplikacja otwiera go od razu (odtwarzacz Apple po ok. 1,5 s, VLC po ok. 3 s), zamiast czekać 6 s albo aż ruszy sam.
- Sprawdzona rezerwa: gdy obraz stoi 3 s, bo źródło milczy, aplikacja łączy się na chwilę z zapasowym źródłem z innego konta. Jeśli daje ono obraz, a główne nadal milczy, przełącza po ok. 5 s stania. Źródło, które nie odpowiedziało, jest pomijane.
