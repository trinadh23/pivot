use 5.010;
use warnings;
use strict;
use Carp;
use Data::Dumper;
use DateTime;
use DBI;
use Text::CSV_XS;

use FTFCU::apwxvars;

my $VERSION = '0.05';

#TNS_SERVICE_NAME=DNATST3 OUTPUT_FILE_PATH='C:\Users\robertl\Desktop\GITHUB\CoreDev-modules\FTFCU-StockUpdate\logs'

process();

sub new {
  my ($class) = @_;

  my $self = bless {}, $class;

  return $self;
}

sub process {

  my $self = __PACKAGE__->new();

  # Read appWorx params
  say localtime . ': AppWorx params received' if $self->get_appworx_params();

  $self->getdbh();

  say localtime . ': Fetch stock symbol list';
  $self->get_symbol_list();

  say localtime . ': Fetch stock pivot data';
  $self->get_stock_pivot_data();

  say localtime . ': Write stock pivot report';
  $self->write_report();

  say localtime . ': Job Finished';

  return 1;

}

sub get_symbol_list {
  my ($self) = @_;

  my $sth = $self->{dbh}->prepare("
    select
      to_char(LISTAGG(upper(cs.cusip), ',') WITHIN GROUP (ORDER BY cs.cusip)) as symbol
    from
    (select distinct (''''||upper(p.cusipnbr)||''' \"'||upper(p.cusipnbr)||'\"') as cusip
    from acct a
    join acctprop ap on a.acctnbr = ap.acctnbr
    join prop p on ap.propnbr = p.propnbr
    left join securityvalue s on p.cusipnbr = s.cusipnumber
    
    where a.curracctstatcd in ('ACT','NPFM')
    and (ap.inactivedate is null or ap.inactivedate > sysdate)
    and p.proptypcd = 'STCK'
    and p.cusipnbr is not null) cs
  ");

  $sth->execute();

  $self->{symbol_list} = $sth->fetchrow_array();

  $sth->finish();

  return 1;
}

sub get_stock_pivot_data {
  my ($self) = @_;

  my $sql = qq(
    with stock_pivot as (
      select *
      from
        (select
          a.acctnbr,
          p.cusipnbr,
          (p.nbrofunits * s.perunitvalueamt) as marketvalue
        from acct a
        join acctprop ap on a.acctnbr = ap.acctnbr
        join prop p on ap.propnbr = p.propnbr
        left join securityvalue s on p.cusipnbr = s.cusipnumber
    
        where a.curracctstatcd in ('ACT','NPFM')
        and (ap.inactivedate is null or ap.inactivedate > sysdate)
        and p.proptypcd = 'STCK'
        and p.cusipnbr is not null) stock_prop
    
        pivot (
         max(marketvalue)
         for cusipnbr
         in ($self->{symbol_list}))
    ),
    
    stock_marketvalue as (
      select
        a.acctnbr,
        round(sum(p.nbrofunits * s.perunitvalueamt), 2) as marketvalue
      from acct a
      join acctprop ap on a.acctnbr = ap.acctnbr
      join prop p on ap.propnbr = p.propnbr
      left join securityvalue s on p.cusipnbr = s.cusipnumber
    
      where a.curracctstatcd in ('ACT','NPFM')
      and (ap.inactivedate is null or ap.inactivedate > sysdate)
      and p.proptypcd = 'STCK'
      and p.cusipnbr is not null
      group by a.acctnbr
    ),
    
    acct_balance as (
      select *
      from
        (select
          pa.persnbr as persnbr,
          a.mjaccttypcd,
          osibank.pack_acct.func_acct_bal(a.acctnbr, 'NOTE', 'BAL', sysdate) as balance
    
        from pers pa
        join acct a on pa.persnbr = a.taxrptforpersnbr
    
        where a.mjaccttypcd in ('MTG', 'CNS', 'CK','SAV')
        and a.curracctstatcd in ('ACT','NPFM','IACT','DORM')
        and exists (select 1
                    from acct z
                    join acctprop ap on ap.acctnbr = z.acctnbr
                    join prop p on ap.propnbr = p.propnbr
                    where z.taxrptforpersnbr = pa.persnbr
                    and (ap.inactivedate is null or ap.inactivedate > sysdate)
                    and p.proptypcd = 'STCK')
        union
    
        select
          pb.persnbr,
          b.mjaccttypcd,
          osibank.pack_acct.func_acct_bal(b.acctnbr, 'NOTE', 'BAL', sysdate) as balance
    
        from pers pb
        join acctacctrolepers ap on pb.persnbr = ap.persnbr
        join acct b on ap.acctnbr = b.acctnbr
    
        where ap.acctrolecd = 'OWN'
        and b.mjaccttypcd in ('MTG','CNS','CK','SAV')
        and b.curracctstatcd in ('ACT','NPFM','IACT','DORM')
        and exists (select 1
                from acct z
                join acctprop ap on ap.acctnbr = z.acctnbr
                join prop p on ap.propnbr = p.propnbr
                where z.taxrptforpersnbr = pb.persnbr
                and (ap.inactivedate is null or ap.inactivedate > sysdate)
                and p.proptypcd = 'STCK')
        ) acts
    
        pivot
    
        (max(balance) as balance for mjaccttypcd in ('SAV' \"SAV\",'CK' \"CK\",'MTG' \"MTG\",'CNS' \"CNS\"))
    
    ),
    acct_avg_balance as (
      select *
      from
        (select
          pa.persnbr as persnbr,
          a.mjaccttypcd,
          osibank.pack_averagedailybalance.func_avgdailybal
          (
            a.acctnbr,
            osibank.pack_acct.func_subacctnbr(a.acctnbr, 'NOTE','BAL'),
            to_char(sysdate - 90,'yyyy-mm-dd'),
            to_char(sysdate,'yyyy-mm-dd'),
            'Y','Y','Y',0,'Y','Y','N'
          ) as avgdailybalance
    
        from pers pa
        join acct a on pa.persnbr = a.taxrptforpersnbr
    
        where a.mjaccttypcd in ('MTG', 'CNS', 'CK','SAV')
        and a.curracctstatcd in ('ACT','NPFM','IACT','DORM')
        and exists (select 1
                    from acct z
                    join acctprop ap on ap.acctnbr = z.acctnbr
                    join prop p on ap.propnbr = p.propnbr
                    where z.taxrptforpersnbr = pa.persnbr
                    and (ap.inactivedate is null or ap.inactivedate > sysdate)
                    and p.proptypcd = 'STCK')
        union
    
        select
          pb.persnbr,
          b.mjaccttypcd,
          osibank.pack_averagedailybalance.func_avgdailybal
          (
            b.acctnbr,
            osibank.pack_acct.func_subacctnbr(b.acctnbr, 'NOTE','BAL'),
            to_char(sysdate - 90,'yyyy-mm-dd'),
            to_char(sysdate,'yyyy-mm-dd'),
            'Y','Y','Y',0,'Y','Y','N'
          ) as avgdailybalance
    
        from pers pb
        join acctacctrolepers ap on pb.persnbr = ap.persnbr
        join acct b on ap.acctnbr = b.acctnbr
    
        where ap.acctrolecd = 'OWN'
        and b.mjaccttypcd in ('MTG','CNS','CK','SAV')
        and b.curracctstatcd in ('ACT','NPFM','IACT','DORM')
        and exists (select 1
                from acct z
                join acctprop ap on ap.acctnbr = z.acctnbr
                join prop p on ap.propnbr = p.propnbr
                where z.taxrptforpersnbr = pb.persnbr
                and (ap.inactivedate is null or ap.inactivedate > sysdate)
                and p.proptypcd = 'STCK')
        ) acts
    
        pivot
    
        (max(avgdailybalance) as avgbalance for mjaccttypcd in ('SAV' \"SAV\",'CNS' \"CNS\",'MTG' \"MTG\",'CK' \"CK\"))
    
    )
    
    select
    a.acctnbr,
    a.curracctstatcd,
    a.currmiaccttypcd,
    to_char(a.contractdate,'mm/dd/yyyy') as contractdate,
    a.taxrptforpersnbr as persnbr,
    p.firstname,
    p.lastname,
    al.creditscore as creditscore_orig,
    pch.creditscore as creditscore_curr,
    al.lnqualitycd as loan_quality_orig,
    (case
       when pch.creditscore >= 730 then 'A+'
       when pch.creditscore >= 700 and pch.creditscore < 730 then 'A'
       when pch.creditscore >= 670 and pch.creditscore < 700 then 'B'
       when pch.creditscore >= 640 and pch.creditscore < 670 then 'C'
       when pch.creditscore >= 610 and pch.creditscore < 640 then 'D'
       when pch.creditscore < 610 then 'F'
    end) as loan_quality_calc,
    (case
    when osibank.pack_loan.func_creditlimit(a.acctnbr, sysdate) is null then
      (case
       when pch.creditscore >= 730 then 75
       when pch.creditscore >= 700 and pch.creditscore < 730 then 75
       when pch.creditscore >= 670 and pch.creditscore < 700 then 70
       when pch.creditscore >= 640 and pch.creditscore < 670 then 65
       when pch.creditscore >= 610 and pch.creditscore < 640 then 60
       when pch.creditscore < 610 then 50
      end)
    when osibank.pack_loan.func_creditlimit(a.acctnbr, sysdate) >=0 then
      (case
       when pch.creditscore >= 730 then 50
       when pch.creditscore >= 700 and pch.creditscore < 730 then 50
       when pch.creditscore >= 670 and pch.creditscore < 700 then 45
       when pch.creditscore >= 640 and pch.creditscore < 670 then 40
       when pch.creditscore >= 610 and pch.creditscore < 640 then 35
       when pch.creditscore < 610 then 25
      end)
    else 0
    end) as max_ltv,
    
    osibank.pack_acct.func_acct_bal(a.acctnbr, 'NOTE', 'BAL', sysdate) as currentbalance,
    osibank.pack_loan.func_creditlimit(a.acctnbr, sysdate) as creditlimit,
    osibank.pack_acct.func_acct_bal(a.acctnbr, 'NOTE', 'BAL', last_day(add_months(sysdate,-1))) as previous_eom_balance,
    
    sm.marketvalue,
    round((osibank.pack_acct.func_acct_bal(a.acctnbr, 'NOTE', 'BAL', sysdate) / sm.marketvalue) * 100, 2) as ltv_balance,
    round((osibank.pack_loan.func_creditlimit(a.acctnbr, sysdate) / sm.marketvalue) * 100, 2) as ltv_creditlimit,
    mg.membergroupcd as seg,
    mg.membergroupdesc as segdesc,
    (select to_char(za.contractdate,'mm/dd/yyyy')
     from acct za
     where za.taxrptforpersnbr = a.taxrptforpersnbr
     and za.currmiaccttypcd = 'DSA'
     and za.curracctstatcd in ('ACT','IACT')
     and rownum = 1) as dsacontractdate,
    
    (select nvl(puf.value, 'N') from pers p left join persuserfield puf on p.persnbr = puf.persnbr and puf.userfieldcd = 'PFI' where p.persnbr = a.taxrptforpersnbr) as pfi,
    (select nvl2(puf.value, 'Y', 'N') from pers p left join persuserfield puf on p.persnbr = puf.persnbr and puf.userfieldcd = 'DSPL' where p.persnbr = a.taxrptforpersnbr) as dsploan,
    (select nvl2(puf.value, 'Y', 'N') from pers p left join persuserfield puf on p.persnbr = puf.persnbr and puf.userfieldcd = 'DSPD' where p.persnbr = a.taxrptforpersnbr) as dspdep,
    
    ab.sav_balance,
    ab.ck_balance,
    ab.mtg_balance,
    ab.cns_balance,
    avb.sav_avgbalance,
    avb.ck_avgbalance,
    avb.mtg_avgbalance,
    avb.cns_avgbalance,
    
    sp.*
    
    from acct a
    left join acctloan al on a.acctnbr = al.acctnbr
    join pers p on a.taxrptforpersnbr = p.persnbr
    left join memberagreement m on a.taxrptforpersnbr = m.primarypersnbr
    left join membergroup mg on m.membergroupcd = mg.membergroupcd
    left join perscreditscorehist pch on pch.persnbr = a.taxrptforpersnbr
    join acct_balance ab on ab.persnbr = a.taxrptforpersnbr
    join acct_avg_balance avb on avb.persnbr = a.taxrptforpersnbr
    left join stock_pivot sp on sp.acctnbr = a.acctnbr
    left join stock_marketvalue sm on sm.acctnbr = a.acctnbr
    
    where a.curracctstatcd in ('ACT','NPFM')
    and exists (select 1
                from acctprop ap
                join prop p on ap.propnbr = p.propnbr
                where ap.acctnbr = a.acctnbr
                and (ap.inactivedate is null or ap.inactivedate > sysdate)
                and p.proptypcd = 'STCK')
    and pch.scoredate = (select max(zpch.scoredate)
                         from perscreditscorehist zpch
                         where zpch.persnbr = pch.persnbr)    
  );

  my $sth = $self->{dbh}->prepare($sql);

  $sth->execute();

  $self->{stock_pivot_data} = $sth->fetchall_arrayref();

  # Get column names
  unshift $self->{stock_pivot_data}, $sth->{NAME};

  $sth->finish();

  return 1;
}

sub write_report {
  my ($self) = @_;

  my $dir = $self->{args}->{ARGV}->{OUTPUT_FILE_PATH};

  if ($dir !~ /\\$/sxm) {
    $dir .= '\\';
  }

  my $dt = DateTime->now(time_zone => 'America/Los_Angeles')->mdy('-');
  my $file = $dir . 'StockPivotReport_' . $dt . '.csv';

  my $csv = Text::CSV_XS->new({binary => 1, auto_diag => 1});

  open my $fh, '>:encoding(utf8)', $file or croak "$file: $!";

  $csv->say($fh, $_) for @{$self->{stock_pivot_data}};

  close $fh;

  return 1;
}

sub get_appworx_params {
  my ($self) = @_;

  my @apwxvars = ('OSIUPDATE', 'OSIUPDATE_PW');

  my $apwxobj = FTFCU::apwxvars->new(1, @apwxvars);

  my $checktempl = {
    ARGV => {
      TNS_SERVICE_NAME => {required => 1, defined => 1},
      OUTPUT_FILE_PATH => {
        required => 1,
        defined  => 1,
        allow    => [sub { -d shift @_ ? return 1 : return 0 }]
      },
    },
    ENV       => {JOBID => {required => 1, defined => 1},},
    APWX_VARS => {
      OSIUPDATE    => {required => 1, defined => 1},
      OSIUPDATE_PW => {required => 1, defined => 1},
    },
  };

  $self->{args} = $apwxobj->validate_args($checktempl);

  carp 'I was passed the following parameters: '
    . Dumper($self->{args}->{ARGV});

  $self->{args}->{ARGV}->{USER} = $self->{args}->{APWX_VARS}->{OSIUPDATE};
  $self->{args}->{ARGV}->{PW}   = $self->{args}->{APWX_VARS}->{OSIUPDATE_PW};

  return 1;
}

sub getdbh {
  my ($self) = @_;

  my $tnsnames = $self->{args}->{ARGV}->{TNS_SERVICE_NAME};
  my $user     = $self->{args}->{ARGV}->{USER};
  my $pw       = $self->{args}->{ARGV}->{PW};

  $self->{dbh}
    = DBI->connect('dbi:Oracle:', "$user\@$tnsnames", $pw,
    {AutoCommit => 0, RaiseError => 1})
    or croak "Unable to connect to DB: $tnsnames $!";

  return;
}

sub DESTROY {

  my $self = shift;

  $self->{dbh}->disconnect() if defined $self->{dbh};

  return 1;
}

1;
