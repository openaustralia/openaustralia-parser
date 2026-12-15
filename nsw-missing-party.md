# NSW members with incomplete party histories

`data/nsw/members.csv` leaves a row's party blank when it isn't known for the
whole row. These are the cases worth checking first.

## A change of party with no verified date

The NSW Parliamentary Record gives a member's party at each election, so where
a member's party differs between two elections in one row, the change happened
some time in between. 307 rows like this are left blank rather than split on an
election day. They include:

- Gareth Ward (Kiama), Liberal Party to Independent. Wikipedia gives 14 May
  2021.
- Leslie Williams (Port Macquarie), The Nationals to Liberal Party. Wikipedia
  gives 20 September 2020.
- Members who left Labor for the Nationalist Party after the 1916 conscription
  split.
- Renamed parties, such as Robert Borsak's Shooters Party, Shooters and
  Fishers Party, and Shooters, Fishers and Farmers Party.

Each one needs a `changed_party` row with a date from a primary source.

## Sources that disagree

- Chris Spence (The Entrance) and Darren Webber (Wyong): the Parliament's
  profiles have them leaving the Liberal Party on 1 September 2014, and
  Wikipedia has February 2014.

## Not enough member ids

Louis Heydon, Broughton O'Conor and Charles Roberts changed party more times
than their member id range (3 to 9) allows, so their rows aren't split.
