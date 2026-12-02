Wersja 3.8.1.

- Gdy serwer dostawcy w ogóle nie odpowie na połączenie (ok. 3 s bez odpowiedzi), aplikacja raz ponawia połączenie z TYM SAMYM źródłem, zanim sięgnie po źródło z innego konta. Raport: pierwsze połączenie wisiało 8 s i kanał przełączał się na inne konto, a drugie połączenie dawało obraz po 0,7 s.
- Przełączenie na zapasowe źródło po 7–9 s bez danych (z miejscem na tę ponowną próbę).
- Komunikat przy automatycznym przełączeniu podaje prawdziwy powód („Kanał nie odpowiada u dostawcy”, „Źródło nie działa u dostawcy”, „Kanał się zacinał”), a nie zawsze „zacinał się”.
