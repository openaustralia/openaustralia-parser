# NSW members with incomplete party histories

`data/nsw/members.csv` leaves a row's party blank when it isn't known for the
whole row. These are the cases worth checking first.

## A change of party with no verified date

The NSW Parliamentary Record gives a member's party at each election, so where
a member's party differs between two elections in one row, the change happened
some time in between. 251 rows like this are left blank rather than split on an
election day. Where Wikipedia gives the day of a change, that day is used. They
include:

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

## Legislative Council rows of three members with many Assembly rows

Louis Heydon (1889 to 1918), Broughton O'Conor (1908 to 1934) and Charles
Roberts (1890 to 1925) already use all of their member ids (3 to 9) on their
Assembly rows, so their Council rows couldn't be split even with dates. They
would stay blank anyway: each changes party only through the 1917 and 1931
mergers, which have no dated source, and Heydon and Roberts have no party for
their first years in the Council.

If someone ever needs more than nine ids, twfy could give them a second block,
such as 3,900,000 plus the NSW id times ten plus a digit, which leaves every
existing id as it is. That means changing `StateMembers::memberIdRange` and the
queries that use it.
