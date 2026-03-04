# ============================================================
# Skrypt: Check-LogonHours.ps1
# Opis:   Sprawdza godziny logowania uzytkownikow w AD
#         Oczekiwany zakres: Pn-Pt, 07:00-15:00
# ============================================================

Import-Module ActiveDirectory

# Godziny logowania w AD sa przechowywane jako tablica 21 bajtow (168 bitow = 24h * 7 dni)
# Kazdy bit = 1 godzina. Kolejnosc: Niedziela=0, Poniedzialek=1 ... Sobota=6
# Offset godzinowy AD jest w UTC - ponizej definiujemy offsetUTC dla Polski (UTC+1 lub UTC+2)
# Jesli serwer jest w UTC+1 (czas zimowy), offset = 1

$offsetUTC = 1   # <-- Zmien na 2 jesli czas letni (CEST)

# Godziny dozwolone: 07:00-15:00 lokalnie => 06:00-14:00 UTC (przy UTC+1)
$godzinaStartUTC = 7 - $offsetUTC   # np. 6 przy UTC+1
$godzinaStopUTC  = 15 - $offsetUTC  # np. 14 przy UTC+1

# Dni dozwolone: Poniedzialek (1) do Piatek (5)
# AD uklada dni: 0=Niedziela, 1=Poniedzialek, 2=Wtorek, 3=Sroda, 4=Czwartek, 5=Piatek, 6=Sobota
$dniDozwolone = @(1, 2, 3, 4, 5)

function Get-LogonHoursText {
    param ([byte[]]$logonHours)

    if ($null -eq $logonHours -or $logonHours.Count -ne 21) {
        return "Brak ograniczen (24/7)"
    }

    $nazwyDni = @("Nd","Pn","Wt","Sr","Cz","Pt","Sb")

    # Zbieramy dla kazdego dnia liste dozwolonych godzin (lokalnych)
    $wyniki = @()

    for ($dzien = 0; $dzien -lt 7; $dzien++) {
        $godzinyDnia = @()
        for ($godz = 0; $godz -lt 24; $godz++) {
            $bitIndex  = $dzien * 24 + $godz
            $byteIndex = [math]::Floor($bitIndex / 8)
            $bitPos    = $bitIndex % 8
            $bit = (($logonHours[$byteIndex] -band (1 -shl $bitPos)) -ne 0)
            if ($bit) {
                # Przelicz UTC -> lokalny
                $godzinaLokalna = ($godz + $offsetUTC) % 24
                $godzinyDnia += $godzinaLokalna
            }
        }

        if ($godzinyDnia.Count -gt 0) {
            $start = "{0:D2}:00" -f $godzinyDnia[0]
            $stop  = "{0:D2}:00" -f ($godzinyDnia[-1] + 1)
            $wyniki += "$($nazwyDni[$dzien]) $start-$stop"
        }
    }

    if ($wyniki.Count -eq 0) { return "Logowanie zablokowane" }
    return ($wyniki -join " | ")
}

function Test-LogonHours {
    param ([byte[]]$logonHours)

    # Jesli logonHours jest puste/null => brak ograniczen => nie spelnia warunku
    if ($null -eq $logonHours -or $logonHours.Count -ne 21) {
        return $false
    }

    # Budujemy mape bitowa: $bitMap[$dzien][$godzina] = $true/$false
    $bitMap = @{}
    for ($dzien = 0; $dzien -lt 7; $dzien++) {
        $bitMap[$dzien] = @{}
        for ($godz = 0; $godz -lt 24; $godz++) {
            $bitIndex  = $dzien * 24 + $godz
            $byteIndex = [math]::Floor($bitIndex / 8)
            $bitPos    = $bitIndex % 8
            $bitMap[$dzien][$godz] = (($logonHours[$byteIndex] -band (1 -shl $bitPos)) -ne 0)
        }
    }

    # Sprawdzamy kazdy bit - czy uklad jest DOKLADNIE Pn-Pt 07:00-15:00 (UTC)
    for ($dzien = 0; $dzien -lt 7; $dzien++) {
        for ($godz = 0; $godz -lt 24; $godz++) {
            $bit = $bitMap[$dzien][$godz]

            $czyDzienDozwolony  = $dniDozwolone -contains $dzien
            $czyGodzDozwolona   = ($godz -ge $godzinaStartUTC) -and ($godz -lt $godzinaStopUTC)
            $powinienByc1       = $czyDzienDozwolony -and $czyGodzDozwolona

            # Jesli bit nie zgadza sie z oczekiwaniem => blad
            if ($bit -ne $powinienByc1) {
                return $false
            }
        }
    }

    return $true
}

# ============================================================
# Pobierz wszystkich uzytkownikow z AD (mozna dodac -SearchBase "OU=...,DC=...,DC=...")
# ============================================================
Write-Host "`n=== Sprawdzanie godzin logowania uzytkownikow AD ===" -ForegroundColor Cyan
Write-Host "Oczekiwany zakres: Poniedzialek-Piatek, 07:00-15:00`n" -ForegroundColor Cyan

Write-Host "Pobieranie listy uzytkownikow z AD..." -ForegroundColor Yellow

$uzytkownicy = Get-ADUser -Filter * -Properties SamAccountName, DisplayName, logonHours, AccountExpirationDate -Server TWOJ.STARY |
               Where-Object { $_.Enabled -eq $true } |
               Sort-Object SamAccountName

$total   = $uzytkownicy.Count
$counter = 0
$csvDane = @()  # kolekcja do eksportu CSV

Write-Host "Znaleziono $total aktywnych uzytkownikow. Rozpoczynam sprawdzanie...`n" -ForegroundColor Yellow

foreach ($user in $uzytkownicy) {
    $counter++
    $nazwa = if ($user.DisplayName) { $user.DisplayName } else { $user.SamAccountName }

    # Pasek postepu
    Write-Progress `
        -Activity "Sprawdzanie godzin logowania" `
        -Status "[$counter / $total] Sprawdzam: $nazwa" `
        -PercentComplete (($counter / $total) * 100)

    $godzinyTekst = Get-LogonHoursText -logonHours $user.logonHours

    # Status godzin
    $statusGodzin = if (Test-LogonHours -logonHours $user.logonHours) { "Wszystko Ok" } else { "Do poprawy" }

    # Wygasniecie konta
    if ($user.AccountExpirationDate) {
        $wygasa       = $user.AccountExpirationDate.AddDays(-1)
        $dniDo        = ($wygasa - (Get-Date)).Days
        $wygasaTekst  = $wygasa.ToString("dd.MM.yyyy")

        if ($dniDo -lt 0) {
            $expiryInfo  = "Konto wygaslo: $wygasaTekst"
            $expiryColor = "DarkRed"
            $statusKonta = "Wygasle"
        } elseif ($dniDo -le 30) {
            $expiryInfo  = "Wygasa: $wygasaTekst (za $dniDo dni!)"
            $expiryColor = "Yellow"
            $statusKonta = "Wygasa wkrotce"
        } else {
            $expiryInfo  = "Wygasa: $wygasaTekst (za $dniDo dni)"
            $expiryColor = "Gray"
            $statusKonta = "Aktywne"
        }
    } else {
        $wygasaTekst = "Brak"
        $dniDo       = ""
        $expiryInfo  = "Konto bez daty wygasniecia"
        $expiryColor = "Gray"
        $statusKonta = "Bez daty wygasniecia"
    }

    if ($statusGodzin -eq "Wszystko Ok") {
        Write-Host "[$counter/$total] $nazwa -> Wszystko Ok ($godzinyTekst)" -ForegroundColor Green
    } else {
        Write-Host "[$counter/$total] $nazwa -> Do poprawy ($godzinyTekst)" -ForegroundColor Red
    }
    Write-Host "            $expiryInfo" -ForegroundColor $expiryColor

    # Dodaj wiersz do CSV
    $csvDane += [PSCustomObject]@{
        "Lp"                = $counter
        "Login"             = $user.SamAccountName
        "Nazwa"             = $nazwa
        "Status godzin"     = $statusGodzin
        "Godziny logowania" = $godzinyTekst
        "Status konta"      = $statusKonta
        "Data wygasniecia"  = $wygasaTekst
        "Dni do wygasniecia"= $dniDo
    }
}

# Ukryj pasek po zakonczeniu
Write-Progress -Activity "Sprawdzanie godzin logowania" -Completed

Write-Host "`n=== Koniec raportu | Sprawdzono: $total uzytkownikow ===" -ForegroundColor Cyan

# ============================================================
# Eksport do CSV
# ============================================================
$dataPlik  = Get-Date -Format "yyyy-MM-dd_HH-mm"
$csvSciezka = ".\Raport_LogonHours_$dataPlik.csv"

$csvDane | Export-Csv -Path $csvSciezka -NoTypeInformation -Delimiter ";" -Encoding UTF8

Write-Host "`n=== Raport CSV zapisany: $csvSciezka ===" -ForegroundColor Cyan
