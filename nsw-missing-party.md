# NSW members with incomplete party histories

`data/nsw/members.csv` leaves a row's party blank when it isn't known for the
whole row. These are the cases worth checking first.

## A change of party with no verified date

The NSW Parliamentary Record gives a member's party at each election, so where
a member's party differs between two elections in one row, the change happened
some time in between. 253 rows like this are left blank rather than split on an
election day. Where Wikipedia gives the day of a change, that day is used. They
include:

- Chris Hartcher (Terrigal), Liberal Party to Independent. Wikipedia says only
  February 2014. SBS reported on 19 February 2014 that he had withdrawn from
  the party, the day Spence and Webber did.
- Robert Duncan (Lismore), National Party to Independent during the 1981 to
  1984 parliament.
- Members who left Labor for the Nationalist Party after the 1916 conscription
  split. Wikipedia's members list says they were expelled on 7 November 1916,
  James Arkins' article says 4 November, and the Nationalist Party was formed
  in 1917.
- Mergers rather than renames, such as Liberal Reform Party to Nationalist
  Party (1917), Nationalist Party to United Australia Party (1931), and United
  Australia Party to Democratic Party and Liberal Party (1943 to 1945).

A renamed party (Free Trade to Liberal Reform, Progressive to Country, Country to National Country to
National Party to The Nationals, Shooters to Shooters, Fishers and Farmers,
Call to Australia to Christian Democratic, Liberal Democrats to Libertarian)
is not a change of party: the row takes the name the party had when it ended.

Each one needs a `changed_party` row with a dated source.

## A probable error

- Ernest Page (1981 to 2003) is listed as Australian Labor Party, then National
  Party.

## A period with no party

- Evelyn Barron (Legislative Council, 1963 to 1976) and Charles Waddell
  (Legislative Council, 1934 to 1943) have a party only for the later part of
  their term, so their rows stay blank.

## Not enough member ids

Louis Heydon, Broughton O'Conor and Charles Roberts changed party more times
than their member id range (3 to 9) allows, so their rows aren't split.
