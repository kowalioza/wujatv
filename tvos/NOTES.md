Wersja 1.2.1 – poprawki odtwarzania kanałów.

- Gdy dostawca wysyła porcję danych i od razu zamyka połączenie, aplikacja nie ponawia już połączeń w kółko: sprawdza limit połączeń konta (komunikat, gdy konto gra na innym urządzeniu) i odtwarza kanał z listy HLS dostawcy.
- Kanały 4K (HEVC) od razu idą przez VLC, bez sekundy straty na próbę.
- Odtwarzacz Apple nie zaczyna już dwie minuty za nadawaniem, gdy serwer przyśle duży zapas.
- Dokładniejszy raport (odpowiedź serwera, zgubione klatki, limit połączeń konta).
