from pyftpdlib.authorizers import DummyAuthorizer
from pyftpdlib.handlers import FTPHandler
from pyftpdlib.servers import FTPServer
import os
import tempfile
root=tempfile.TemporaryDirectory()
os.mkdir(root.name+"/3DS")
a=DummyAuthorizer()
a.add_anonymous(root.name,perm='elradfmwMT')
class H(FTPHandler):
 authorizer=a
 def pre_process_command(self,line,cmd,arg):
  if cmd!='PASS': print(cmd,repr(arg))
  if cmd in ['MKD','SIZE','MDTM','STOR','MLST','CWD'] and arg and not os.path.isdir(os.path.dirname(self.fs.ftp2fs(arg.rstrip('/'))+('/' if arg.endswith('/') else ''))):
   return self.respond('553 No such file or directory')
  return super().pre_process_command(line,cmd,arg)
 def respond(self,resp,*args,**kw):
  print(resp[:80])
  return super().respond(resp,*args,**kw)
FTPServer(('127.0.0.1',21395),H).serve_forever()
