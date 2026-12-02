Wersja 3.11.1 – poprawki po raporcie z 3.11.0.

- Zmiana kanału czekała do 8 s na „zwolnienie połączenia”: aplikacja uznała konto za wymagające długiego czekania po trafieniu na kanały wyłączone u dostawcy (zachowują się tak samo jak zawieszone połączenie). Teraz konto jest tak oznaczane dopiero, gdy ponowione połączenie faktycznie da obraz; dotychczasowe oznaczenie zostało skasowane.
- Fałszywy „Brak sygnału”: czas czekania na zwolnienie połączenia nie liczy się już do limitu „kanał nie przysłał danych”.
- Kanał odrzucany przez dostawcę (np. HTTP 407): po trzeciej odmowie od razu zapasowe źródło albo plansza, zamiast ponawiania przez kilkanaście sekund.
