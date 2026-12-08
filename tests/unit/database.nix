# nixlab.database's password converges (lib/apps/database.nix): an init
# container sets the role's password to the Secret's at every start, from a
# file, and the pod (and its apps') restart when the Secret's encrypted file
# changes (platform/core/secrets.nix).
{
  expect,
  is,
  lib,
  mkNixlab,
  mkTestLab,
  testLabArgs,
  pkgs,
  testLib,
}:

let
  dbApp = {
    extraAppModules = [
      (
        { lib, nixlab, ... }:
        lib.mkMerge [
          (nixlab.database {
            name = "myapp-db";
            namespace = "myapp";
          })
          (nixlab.webApp {
            name = "myapp";
            image = "docker.io/traefik/whoami:v1.11.0";
            port = 80;
            secretEnv.DB_PASSWORD = {
              secret = "myapp-db";
              key = "password";
            };
          })
        ]
      )
    ];
  };
  lab = mkTestLab dbApp;
  objectOf =
    l: app: kind: name:
    lib.findFirst (
      o: o.kind == kind && o.metadata.name == name
    ) null l.nixidyEnv.config.build._transformedObjects.${app};
  sts = objectOf lab "myapp-db" "StatefulSet" "myapp-db";
  pod = sts.spec.template.spec;
  init = lib.findFirst (c: c.name == "password") null (pod.initContainers or [ ]);
  script = lib.elemAt init.command 2;
  volume = lib.findFirst (v: v.name == "password") null pod.volumes;
  envOf = c: lib.listToAttrs (map (e: lib.nameValuePair e.name e) (c.env or [ ]));

  hashOf =
    l: app: kind: name:
    (objectOf l app kind name).spec.template.metadata.annotations."nixlab.dev/secrets-hash" or null;

  pg = pkgs.postgresql;
  scriptFile = pkgs.writeText "database-password.sh" script;
in
{
  database-password =
    let
      secretsDir =
        pkgs.runCommand "secrets-k8s"
          {
            nativeBuildInputs = [ pkgs.yq-go ];
          }
          "cp -r ${../secrets/k8s} $out; chmod -R u+w $out; yq -i '.stringData.password = \"rotated\"' $out/myapp/myapp-db.yaml";
      rotatedLab = mkNixlab (testLabArgs dbApp // { inherit secretsDir; });
    in
    expect "database-password" [
      (is (
        init != null && (lib.head pod.containers).name == "postgres"
      ) "an init container sets the password before Postgres starts")
      (is (
        lib.elem {
          name = "password";
          mountPath = "/run/nixlab-database";
          readOnly = true;
        } init.volumeMounts
        && volume.secret.secretName == "myapp-db"
        &&
          volume.secret.items == [
            {
              key = "password";
              path = "password";
            }
          ]
        && volume.secret.defaultMode == 288
        && (envOf init).PASSWORD_FILE.value == "/run/nixlab-database/password"
      ) "it reads the password from the Secret, mounted as a file (0440)")
      (is (
        lib.all (e: !(e ? valueFrom)) init.env
        &&
          init.command == [
            "/bin/sh"
            "-c"
            script
          ]
        && !(init ? args)
      ) "the password is in no environment variable or argument of it")
      (is (
        lib.hasInfix ''\set password `cat "$PASSWORD_FILE"`'' script
        && lib.hasInfix ''ALTER ROLE :"role" PASSWORD :'password';'' script
        && lib.hasInfix "log_statement=none" script
        && lib.hasInfix "log_min_error_statement=panic" script
        && lib.hasInfix "listen_addresses= " script
      ) "psql reads it from the file into a variable, on a socket-only server that logs no statements")
      (is (
        !(lab.nixidyEnv.config.nixlab.secrets.values.myapp_myapp-db_password.source ? database)
      ) "no `database` hint for `nixlab secrets set`: a new password applies itself")
      (is (
        hashOf lab "myapp-db" "StatefulSet" "myapp-db" != null
        && hashOf lab "myapp" "Deployment" "myapp" != null
        &&
          hashOf lab "myapp-db" "StatefulSet" "myapp-db"
          != hashOf rotatedLab "myapp-db" "StatefulSet" "myapp-db"
        && hashOf lab "myapp" "Deployment" "myapp" != hashOf rotatedLab "myapp" "Deployment" "myapp"
      ) "a changed encrypted file restarts the database and its app (their pod template's secrets-hash)")
      (is (
        hashOf lab "pihole" "Deployment" "pihole" == hashOf rotatedLab "pihole" "Deployment" "pihole"
      ) "and nothing else")
    ];

  # The init container's script, run for real against a Postgres in the
  # build sandbox, through stand-ins for psql and pg_ctl that record their
  # command lines and the SQL they're given before running the real ones.
  database-password-script = testLib.mkSandboxTest {
    name = "database-password-script";
    runtimeInputs = [
      pg
      pkgs.coreutils
      pkgs.gnugrep
    ];
    setup = ''
      export PGUSER=app PGDATA=$TMPDIR/data/pgdata
      mkdir -p $TMPDIR/data $TMPDIR/secret $TMPDIR/bin $TMPDIR/sock
      printf 'old-pass-1\n' > $TMPDIR/oldpw
      # As the image creates it: the user the superuser, trusted on the socket.
      initdb -D "$PGDATA" -U app --pwfile=$TMPDIR/oldpw -A trust >/dev/null
      printf 'N3w-s3cret-v4lue' > $TMPDIR/secret/password
      export PASSWORD_FILE=$TMPDIR/secret/password
      for c in psql pg_ctl; do
        {
          echo '#!${pkgs.runtimeShell}'
          echo "printf '%s\n' \"$c \$*\" >> $TMPDIR/argv"
          if [ "$c" = psql ]; then
            echo "tee -a $TMPDIR/sql | exec ${pg}/bin/$c \"\$@\""
          else
            echo "exec ${pg}/bin/$c \"\$@\""
          fi
        } > $TMPDIR/bin/$c
        chmod +x $TMPDIR/bin/$c
      done
      export PATH=$TMPDIR/bin:$PATH
      : > $TMPDIR/argv; : > $TMPDIR/sql
      # login <password>: whether it logs in as app with it (a server that
      # asks for the password).
      printf 'local all all scram-sha-256\n' > $TMPDIR/hba
      login() {
        ${pg}/bin/pg_ctl -D "$PGDATA" -w -l $TMPDIR/verify.log -o "-c listen_addresses= -c unix_socket_directories=$TMPDIR/sock -c hba_file=$TMPDIR/hba" start >/dev/null || return 2
        rc=0
        PGPASSWORD=$1 ${pg}/bin/psql -X -h $TMPDIR/sock -d postgres -tAc 'select 1' >/dev/null 2>&1 || rc=1
        ${pg}/bin/pg_ctl -D "$PGDATA" -m fast -w stop >/dev/null
        return $rc
      }
    '';
    steps = [
      {
        desc = "a new database (no PG_VERSION): left to the image, nothing run";
        succeed = "mkdir -p $TMPDIR/new && PGDATA=$TMPDIR/new sh ${scriptFile} >out-new 2>&1 && grep -q 'a new database' out-new && [ ! -s $TMPDIR/argv ]";
      }
      {
        desc = "before: the database has the password it was created with";
        succeed = "login old-pass-1 && ! login N3w-s3cret-v4lue";
      }
      {
        desc = "the script sets the role's password";
        succeed = "sh ${scriptFile} >out 2>&1 || { cat out; false; }";
      }
      {
        desc = "its server is stopped again";
        succeed = "! ${pg}/bin/pg_ctl -D \"$PGDATA\" status >/dev/null";
      }
      {
        desc = "psql was given ALTER ROLE with the password from its variable";
        succeed = "grep -qF 'ALTER ROLE :\"role\" PASSWORD :'\"'\"'password'\"'\"';' $TMPDIR/sql && grep -qF 'cat \"$PASSWORD_FILE\"' $TMPDIR/sql && grep -q '^psql .*-v role=app' $TMPDIR/argv";
      }
      {
        desc = "the password is on no command line, in no SQL text and in no output";
        succeed = "grep -q '^pg_ctl ' $TMPDIR/argv && ! grep -qF N3w-s3cret-v4lue $TMPDIR/argv $TMPDIR/sql out";
      }
      {
        desc = "its server logs no statements and listens on no network address";
        succeed = "grep -q '^pg_ctl .*log_statement=none' $TMPDIR/argv && grep -q '^pg_ctl .*listen_addresses= ' $TMPDIR/argv";
      }
      {
        desc = "after: the database has the Secret's password, not the old one";
        succeed = "login N3w-s3cret-v4lue && ! login old-pass-1";
      }
      {
        desc = "at the next start (the same password): it runs again, fine";
        succeed = "sh ${scriptFile} >out2 2>&1 && login N3w-s3cret-v4lue";
      }
      {
        desc = "a missing password file: it fails, the database untouched";
        succeed = "! PASSWORD_FILE=$TMPDIR/none sh ${scriptFile} >out3 2>&1 && login N3w-s3cret-v4lue";
      }
    ];
  };
}
