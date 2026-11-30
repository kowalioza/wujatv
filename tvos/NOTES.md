Wersja 2.9.1.

- Dostawcy nadający porcjami (przerwy 5–12 s między porcjami, jak na drugim koncie): aplikacja uczy się typowej przerwy dla konta i od razu startuje kanał z pasującym zapasem zamiast zacinać się przy 2 s.
- Po ponownym połączeniu serwer potrafił wysłać jeszcze raz ostatnie kilkadziesiąt sekund – taka powtórka jest teraz wycinana (pilnowanie czasu obrazu), więc obraz nie cofa się i nie buforuje.
- „Szybkie ponowne połączenie” wyłącza się dla całego konta, gdy u danego dostawcy nie pomaga.
- Odtwarzacz Apple: lista startowa czeka, aż pierwsza porcja od serwera zostanie pocięta – koniec startu kilkanaście sekund za nadawaniem i przeskoku po 2 s.
