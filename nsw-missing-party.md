# NSW members with incomplete party histories

`data/nsw/members.csv` leaves a row's party blank when it isn't known for the
whole row. These are the cases worth checking first.

## A change of party with no verified date

The NSW Parliamentary Record gives a member's party at each election, so where
a member's party differs between two elections in one row, the change happened
some time in between. 268 rows like this are left blank rather than split on an
election day. They include:

- Gareth Ward (Kiama), Liberal Party to Independent in May 2021. Reports from
  13 and 14 May 2021 differ on the day, and say he left the party room rather
  than the party.
- Rob Oakeshott (Port Macquarie), National Party to Independent in March 2002.
  Only Wikipedia gives a day.
- Helen Sham-Ho (Legislative Council), Liberal Party to Independent in 1998.
- Chris Hartcher (Terrigal), Liberal Party to Independent. SBS reported on
  19 February 2014 that he had withdrawn from the party.
- Members who left Labor for the Nationalist Party after the 1916 conscription
  split.
- Mergers rather than renames, such as Liberal Reform Party to Nationalist
  Party (1917), Nationalist Party to United Australia Party (1931), and United
  Australia Party to Democratic Party and Liberal Party (1943 to 1945).

A renamed party (Free Trade to Liberal Reform, Country to National Country to
National Party to The Nationals, Shooters to Shooters, Fishers and Farmers,
Call to Australia to Christian Democratic, Liberal Democrats to Libertarian)
is not a change of party: the row takes the name the party had when it ended.

Each one needs a `changed_party` row with a date from a primary source.

## Sources that disagree

- Chris Spence (The Entrance) and Darren Webber (Wyong): the Parliament's
  profiles have them leaving the Liberal Party on 1 September 2014, but SBS
  reported on 19 February 2014 that they had withdrawn from it.
- Richard Jones (Legislative Council, 1988 to 2003) is listed as Christian
  Democratic Party, then Independent, and Ernest Page (1981 to 2003) as
  Australian Labor Party, then National Party. Both look like errors in the
  compiled list.

## A period with no party

- Evelyn Barron (Legislative Council, 1963 to 1976) and Charles Waddell
  (Legislative Council, 1934 to 1943) have a party only for the later part of
  their term, so their rows stay blank.

## Not enough member ids

Louis Heydon, Broughton O'Conor and Charles Roberts changed party more times
than their member id range (3 to 9) allows, so their rows aren't split.
