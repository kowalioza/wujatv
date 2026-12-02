Wersja 3.7.1.

- Reakcja na zmianę sieci: po powrocie łącza albo zmianie Wi-Fi/kabel kanał łączy się z dostawcą od razu, jeśli dane stoją (wcześniej czekał, aż cisza serwera dojdzie do 14 s). Gdy dane płyną – nic się nie dzieje.
- Lżejszy bufor kanału: bez przesuwania całej tablicy przy każdej porcji danych i z szybkim wyszukiwaniem miejsca odczytu (mniej pracy procesora, szczególnie przy 4K/HEVC przez VLC).
- W dzienniku i raporcie: co ile sekund kanał nadaje klatki kluczowe i jak długie są odcinki – dane do skrócenia odległości od nadawania na kanałach z rzadkimi klatkami kluczowymi.
- Test przy każdym budowaniu obejmuje teraz także bufor kanału (130 MB danych, zgodność każdego odczytu).
